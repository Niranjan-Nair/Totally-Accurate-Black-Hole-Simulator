# Loop: a quasar that comes out of the physics

Goal (user, 2026-12-07): at 30 fps, the simulation becomes a quasar under the right conditions without being told what one is.
Its inputs are what nature sets (the hole's mass, spin and charge; how much gas reaches it, and that gas's magnetic flux), and
everything else (how bright, how hot, thin disc or hot flow, jets, winds, the dust round it) has to follow from published physics
of black holes and their discs. No preset, label or branch anywhere says "quasar"; whether it looks like one is for the reader to judge.

Iterations alternate between performance and features; each is pushed to the `experimental` branch.

## Roadmap (features)
1. Accretion state from the gas supply: ṁ = Ṁ/Ṁ_Edd; hot two-temperature flow where ṁ < ṁ_crit(r) (strong-ADAF principle,
   Narayan & Yi 1995; ṁ_crit ≈ 1.3 α² (Esin, McClintock & Narayan 1997), ∝ r^−½ at large r (Abramowicz et al. 1995)); the thin disc
   truncated at r_tr outside it; luminosity from the binding energy at r_tr (thin) and the ADAF's efficiency (hot); hot-flow density
   from the self-similar ADAF (Narayan & Yi 1995; Mahadevan 1997).
2. Jets from the magnetic flux the flow carries to the horizon (Blandford & Znajek 1977; P = κ Φ² Ω_H² / 4πc, Tchekhovskoy et al. 2010).
3. The disc's thickness from radiation pressure (Shakura & Sunyaev 1973 zone A), up to a slim disc near Eddington (Abramowicz et al. 1988).
4. Winds where the disc's own light can lift its gas (radiation-driven; Proga, Stone & Kallman 2000).
5. Dust where the light is weak enough for grains to survive: the sublimation radius ∝ L^½ (Barvainis 1987).

## Roadmap (performance)
- Parallel reductions for the per-frame gas passes (flowRate, flowMeans: one thread a ring today).
- Profile the trace and shade kernels; the frame is ~24 ms of rendering at 1788 × 1118.
- Keep every new feature within 30 fps: measure after each.

## Log

### Iteration 1 (feature): the gas supply decides the flow
- `KerrPhysics/Accretion.swift` + 5 tests. Input: Ṁ in M☉/yr ("Fed by a gas supply" in the panel; `supply` in settings). Out: ṁ = Ṁ/Ṁ_Edd,
  the thin disc's inner edge r_tr (strong-ADAF principle with ṁ_crit ≈ 0.3 α², α = 0.3, ∝ r^−½ beyond 10³ R_S), efficiency, L/L_Edd.
- Checks: L_Edd = 1.26×10³⁸ erg/s/M☉; Novikov–Thorne 15.6% at a = 0.9; the state change falls at 1–5% L_Edd for a ≤ 0.9 (seen at 1–4%:
  Maccarone 2003); r_tr only recedes as Ṁ falls.
- App: the disc's temperature comes from Ṁ; inside r_tr the gas is dark in the optical and thin, τ_es ≈ 40 ṁ (r/R_S)^−½.
- At 10⁸ M☉: 0.5 M☉/yr gives ṁ = 0.22, L ≈ 0.35 L_Edd ≈ 4×10⁴⁵ erg/s, a blue-white disc to the ISCO; 3×10⁻³ M☉/yr gives no thin disc
  inside 300 M (r_tr ~ 10⁵⁻⁶ M) and the hole goes dark in visible light.

### Iteration 2 (performance): where the shading time goes
- Measured at 1788 × 1118, 8 samples per M (`--bench --samples 8`): shade 15.4 ms, of which the sub-grid turbulence (`eddy`) is 11 ms and
  its reads of the 16 MB field texture ~8.6 ms (scattered reads at the finest mip). Markers, corona shadows: < 0.5 ms each.
- Stochastic texture filtering (Pharr et al. 2024): each sample reads one mip level, chosen at random in proportion, not two blended.
  Unbiased; the pictures differ by ≤ 1/255 at the 99th percentile. Shade 15.7 → 13.5 ms (quasar look), 12.5 → 11.4 ms (default look).
- The app's frame budget is 28 ms (30 fps): the time saved goes into samples and resolution.
- Next performance targets: the trace (17.9 ms at full resolution, every frame while the camera moves), and the field's cache misses.

### Iteration 3 (feature): thickness from radiation pressure
- `Accretion.thickness`: H = (3/2)(Ṁc²/L_Edd) J(r) r_g (Shakura & Sunyaev 1973 zone A), taken where H/R is greatest (r = 9/4 r_in);
  floor 0.005 (gas pressure), cap 0.3 (slim discs, Abramowicz et al. 1988), and the renderer's own cap 0.15. Test: 0.037 at ṁ = 0.1, a = 0;
  mass-independent.
- With a supply set, the panel shows the thickness instead of a slider. At 0.5 M☉/yr onto 10⁸ M☉ (0.39 L_Edd) it saturates at 0.15.
- Known limit: the renderer has one H/R for the whole disc; real zone-A discs have constant H, so H/R falls outward as 1/r.
- Known limit: with ṁ_crit flat inside 10³ R_S, the thin disc's edge jumps from the ISCO to ≳ 2000 M as ṁ falls through ṁ_crit
  (evaporation models jump too, to ~ 300 R_S: Meyer, Liu & Meyer-Hofmeister 2000; observed hard states show 10–100 r_g).

### Iteration 4 (performance): ray steps grow with radius
- Inside the disc's extent, steps were capped at 3 M, so a ray leaving a 1000 M disc took ~330 RK4 steps. Now the cap is max(3 M, 0.08 r):
  bending there is slight, and the gas pieces are still cut where they get too long (by bisection on the step's cubic), as before.
- Trace at 1788 × 1118: 17.7 → 8.4 ms (quasar look, 22 M out, 1000 M disc); 53.8 → 14.3 ms (60 M out, 5° above the plane).
  Pictures: 99.9th-percentile difference ≤ 1/255 (one pixel off by 13/255 in the grazing view). 108 tests pass.

### Iteration 5 (feature): the hot flow's density from the supply
- `Accretion.hotDensity`: self-similar ADAF, n_e = 6.3×10¹⁹ α⁻¹ c₁⁻¹ c₃^−½ m⁻¹ ṁ (r/R_S)^−3/2 (Narayan & Yi 1995; Mahadevan 1997).
  With a supply set, the radio view's mass is the hole's and its density is this (matched at 10 M to the renderer's r^−1.1 profile);
  the hot flow fills only the region inside the thin disc's edge.
- Test: from the measured accretion rates (M87* ~ 3×10⁻⁴ M☉/yr, Sgr A* ~ 10⁻⁸ M☉/yr) it gives the EHT fits' densities within ×4.
- At 6.5×10⁹ M☉, a = 0.9, 230 GHz (shots/14-radio-supply.png): 3×10⁻⁶ M☉/yr is too faint to see; 3×10⁻⁴ M☉/yr shows a bright ring
  round the shadow, as the EHT saw; 30 M☉/yr (0.21 ṁ_Edd) has a thin disc to the ISCO, no hot flow, nothing at 230 GHz.
- Jets: with no hot flow, none (thin discs hold little magnetic flux on the hole: Lubow, Papaloizou & Pringle 1994), so a fast-fed hole comes
  out radio-quiet, as ~90% of quasars are. The radio-loud 10% would need the flux carried in; not modelled yet.
- Known limit: the hot flow's efficiency, η ṁ/ṁ_crit, is the classic ADAF scaling; with direct electron heating it is higher at very low ṁ
  (Xie & Yuan 2012), so the HUD's luminosity for M87*-like holes is too low.

### Iteration 6 (performance): the turbulence field block-compressed
- The fine field (512 × 256 × 128, 8 mip levels) is now BC4 (4 bits a texel instead of 8), encoded on the CPU at start-up (+0.7 s).
  Its reads were most of the shading's time and are bound by memory traffic.
- Shade at 1788 × 1118, 8 samples, quasar look, 3 runs each: 10.5–11.3 ms against 13.3–15.0 ms (≈ −21%). Pictures: ≤ 2/255 apart.
- `--nobc4` keeps the old 8-bit texture, for comparison.

### Iteration 7 (feature): the Eddington limit
- Fed past what its light allows, L = L_Edd (1 + ln(L₀/L_Edd)) (Shakura & Sunyaev 1973; Poutanen et al. 2007): ten times the supply
  gives 3.3 L_Edd, not 10. Test added. The disc's temperature follows the limited luminosity.

### Iteration 8 (performance): measuring the app itself; column bake
- `BH_STATS=1` prints the app's frame statistics once a second (GPU ms, gas ms, resolution, samples, canvas); `BH_TURN=1` keeps the camera
  turning so every frame traces again.
- The app on this Mac (2560 × 1600 window) with the user's prefs (gas map detail 3, budget 11 ms, 4 samples) and the quasar look:
  22–30 fps, GPU 27–50 ms, and the live view drops to ~650 × 400. The bench at 1788 × 1118 (gas detail 1) adds to ~26 ms. The difference
  is mostly the gas map at detail 3 (1536 × 1024 × 64, rebuilt every frame: 11–20 ms; detail 1: 2–3 ms) and the 11 ms budget, which
  makes the app cut resolution to chase a frame rate it can't reach.
- `bakeGasCol`: a thread a column of the gas map, with what is the same at every height worked out once: 8–12% off the bake (11.7 → 10.9 ms
  at detail 3, 2.6 → 2.3 ms at detail 1); identical maps (≤ 1/255). `--nocolumns` for the old kernel.
- The GPU's clocks make single timings vary by up to ±40%; comparisons are now alternated and repeated.

### Iteration 9 (feature): thickness that varies with radius
- Fed by a supply with a thin disc, H/R(r) = H_peak J(r)/r × (27/4 r_in), J = 1 − (1 − j)√(r_in/r): constant H in the radiation-pressure
  zone (Shakura & Sunyaev 1973), so H/R falls as 1/r outward, down to a 0.005 gas-pressure floor, and is capped at the renderer's 0.15.
  It is zero-thickness at a zero-torque inner edge, as J is.
- Used wherever the shader finds where the gas is (the trace's gas slab, the optical depth, nodes, the corona's light sweep); the
  clumps' horizontal sizes still use the peak H. Sample rates use max(H/R, H_peak/4), so a thin outer disc costs at most 4× the samples.
- 0.5 M☉/yr onto 10⁸ M☉, from 150 M, 9° above the plane (shots/15-thickness-profile.png): the inner disc bulges, the outer disc lies flat.
- Bench (1788 × 1118, 8 samples): gas 3.3, trace 9.1, shade 12.1 ms (within the GPU's clock noise of before).

### Iteration 10 (performance): big gas maps every other frame
- Maps at detail 2–3 (≥ 1024 wide) are made every other frame. The rays look up the gas where the orbit has carried it since,
  φ − Ω(r) Δt (`u.stale`), and only the clumps' slow growth and decay lags a frame. `--noreuse` turns it off; `--stale M` renders a
  still from a map made M earlier.
- Check (900 × 560, detail 3, map 0.4 M old, one frame at the default speed): against a fresh map, mean 0.29/255, p99 3/255; uncorrected
  0.55/255; corrected the wrong way 1.0/255.
- App, quasar look (0.5 M☉/yr onto 10⁸ M☉), the user's prefs (detail 3, 11 ms budget), 2560 × 1600 window:
  still 30 fps at GPU 20.5 ms (27 ms without); turning every frame 30 fps at GPU 22–24 ms. Before iterations 6–10, still: 22–26 fps at 41–50 ms.
- Undone (2026-12-28): on the default black hole at Best, the clouds near the hole jittered. Not everything in the map turns with the orbit:
  the plunge's gas turns faster and falls in, the flow's patterns move at their own speeds, and the swelling turns zone by zone. Frames
  from an old map then sit off their neighbours' mean (0.5 M frames, r < 0.3 of the half-width: 1.30/255, against 1.09 made afresh; 1.20
  with the plunge off). The map is made afresh every frame again: 17 ms on the GPU at detail 2 (1800 × 1170), about 8.6 ms a frame more.
- While turning, the app holds the live view at 640 × 400, because the user's 11 ms budget is below what the frame takes; with the
  default 28 ms it would spend the headroom on resolution.

### Iteration 11 (feature): the disc's outer edge from self-gravity
- `Accretion.ring` solves a thin disc's local structure from first principles (viscous Σ, radiative diffusion, gas + radiation pressure,
  electron scattering + Kramers opacity; Shakura & Sunyaev 1973, conventions of Frank, King & Raine 2002) and gives Toomre's Q.
  `selfGravityRadius`: where Q first drops below 1 (Paczyński 1978; Goodman 2003). Fed by a supply, the disc ends there if that is nearer
  than its size setting; the HUD says where.
- Tests: in the radiation-pressure zone it reproduces H = 3κṀJ/8πc exactly (to 3%); in the Kramers zone Σ ∝ R^−3/4 and H/R ∝ R^1/8.
  At 0.3 L_Edd: Q = 1 at 59,000 M for 10⁷ M☉, 6,050 M for 10⁸ M☉, 1,200 M for 10⁹ M☉, 571 M for 10¹⁰ M☉ (Goodman: 10³–10⁴ r_g for
  quasars); a 10 M☉ hole's disc never turns self-gravitating.
- So only the heaviest holes' discs end inside the renderer's 1000 M (shots/16-self-gravity-edge.png: 10¹⁰ M☉, 60 M☉/yr).
- Known limit: with a supply on, the panel's Size is lowered to this edge and stays there if the supply is turned off.
- I first checked against coefficients recalled from Frank, King & Raine's eq. 5.49; they weren't self-consistent (wrong from memory), so
  the tests check exact limits instead.

### Iteration 12 (performance): start-up; where the frame time goes now
- The cloud noise (0.45 s) and the fine field with its BC4 compression (~0.7 s) come out the same every time (fixed seeds), so they are
  made once and read from ~/Library/Caches/Black Hole (2 MB + 9.6 MB). Start-up 1.98 → 1.1 s; the picture is byte-identical. Most of
  the rest is compiling the shaders.
- Fewer nodes per piece of ray (5 → 3 at the least): slower here and visibly different at grazing angles; reverted.
- At the app's live 640 × 400: trace 1.3 ms, shade 2.5 ms, gas map 4 ms (detail 1) or 12 ms every other frame (detail 3), gas sim ~4 ms.
  The app reports 18–20 ms GPU while turning either way: capped at 30 fps the GPU clocks down, so light frames take longer. Against
  an 11 ms budget the resolution controller reads that as overload and stays at its lowest scale.

## Where the loop stopped (after iteration 12)
- Fed 0.5 M☉/yr, a 10⁸ M☉ hole spinning at 0.9 becomes, from the physics alone: ~4.8×10⁴⁵ erg/s (0.39 L_Edd), a 17%-efficient thin disc
  to the ISCO, ~10⁵ K and blue-white, puffed up by its own radiation near the hole, no hot flow and no jet (radio-quiet), turning
  self-gravitating at ~6000 M. Starve it (≲ 3×10⁻³ M☉/yr) and the thin disc retreats beyond 1000 M: dark in visible light, a faint hot flow
  that shows as an EHT-like ring at 230 GHz. Nothing in the code is told which of these it is making; only comments cite the papers.
- At 30 fps in the app with the user's preferences (gas detail 3, 2560 × 1600 window), still and while turning.
- 112 tests pass.
- Not modelled: radiation-driven winds (Proga, Stone & Kallman 2000), the broad-line region and the dusty torus (both far outside the
  renderer's 1000 M), jets from magnetic flux carried in with the gas (the radio-loud ~10%), the corona's share of the power.

## Iteration 13 (feature): jets from spin and magnetic flux
- New input next to the gas supply: the magnetic flux the gas carries onto the hole, φ = Φ/√(Ṁ r_g² c), saturating at the
  magnetically arrested value 47 (Tchekhovskoy, Narayan & McKinney 2011). KerrPhysics Jet: Blandford–Znajek power
  η = (κ/4π) φ² Ω_H² f(Ω_H) (Tchekhovskoy et al. 2010), 140% of Ṁc² at a = 0.99 as their simulations give; none without spin or flux.
- The jets' light in the normal view: synchrotron from a paraboloidal funnel on the horizon, flow accelerating as Γ ≈ Ω_F R
  (Komissarov et al. 2007) to Γ = 10; 10% of the jet's power radiated (Ghisellini et al. 2014), evenly in ln z from 10 to 10⁴ M
  (Ghisellini & Tavecchio 2009); fast-cooled reconnection electrons, p ≈ 2 (Sironi & Spitkovsky 2014), so L'_ν ∝ ν^−1 up to the
  ~160 MeV synchrotron limit; brightness ∝ g³ from the flow's velocity and each ray's momentum. A test integrates the emissivity
  back over the jets and recovers the 10%.
- At 0.5 M☉/yr onto 10⁸ M☉, a = 0.9, φ = 47: jets of 2.6×10⁴⁶ erg/s, 5× the disc's light. From 20° above the disc the jet's base
  is about as bright as the inner disc; looking down the axis its beamed light swamps the disc: a blazar, which nothing named.
  φ = 0 leaves the same quasar radio-quiet. (shots/17-jets.png)
- Not yet: the radio view's jet still follows its old rule; no knots or variability; no inverse-Compton light.
- Cost: within benchmark noise (compiled out with no flux). 118 tests pass.

## Iteration 14 (performance): one eddy generation per sample
- Shading at 1788 × 1118 with the quasar look: ~34 ms, of which the fine turbulence accounts for ~20 (fray off: ~12 ms).
- Each sample summed 2–4 generations of eddies (2–4 reads of the 3-D field). Now it picks one, k with chance w_k²/Σw², scaled by √Σw²:
  the same mean and variance, and the samples a pixel averages blend the generations as the sum did. Shade 35.4 → 33.2 ms (mean of
  4 alternated runs each); images differ by 0.13/255 on average, 3/255 at most.
- Where the rest goes: with the reads replaced by arithmetic noise, only ~3.5 ms more is saved. Most of the turbulence's cost is that
  lumpier gas lets rays further in before it is opaque, so they take more samples: that is the look itself, so it stays.

## Iteration 15 (feature): the radio view's jets from the same physics, self-absorbed
- Fed by a supply, the 230 GHz view's jets are now the visible view's (KerrPhysics Jet), not the hot flow's sheath with its old
  "thin disc to the ISCO: no jet" rule. Their cooled electrons, N(γ) ∝ γ^−3, emit and absorb synchrotron (Rybicki & Lightman 6.36,
  6.53, pitch-averaged; a test checks that where opaque the brightness temperature is the radiating electrons' own, γmc²/3k).
  Near the hole a jet is opaque at 230 GHz: a self-absorbed core, which is what quasars' radio cores are. With no flux, no jets.
- M87*-like case (6.5×10⁹ M☉, 3×10⁻⁴ M☉/yr, φ = 47, 17°): the approaching jet's base shines; the receding one is faint.
  Checked on the way: the M87* preset's ring comes from its jet sheath; the hot flow itself is too cool there at R_high = 160 to show,
  as in EHT's own high-R_high models. Not a regression (the first merge renders the same).
- Radiative transfer in the radio view: steps that are optically thick now use the exact solution for S linear in τ (the α-weighted
  average leant on the far, deeper sample); entering a medium from nothing finds the surface by halving and integrates the layer
  behind it. That removed a sawtooth along opaque jets; faint lines remain at step spacing. The M87* preset changes by ~1/255 on average.
- Fixed on the way: an undefined smoothstep (equal edges) when a thin disc reaches the ISCO.
- shots/18-radio-jets.png: quasar with φ = 47 at 20° above the disc; M87*-like with φ = 47; quasar with no flux (dark).

## Iteration 16 (performance): samples further apart where little light gets through
- Shading's cost is mostly samples deep in lumpy, opaque gas (iteration 14). What lies past a point where only a share T of the light
  still gets through changes the pixel by at most T, so the clouds there needn't be followed as finely: samples twice as far apart below
  T = 30%, four times below 10% (the standard trick of volume renderers).
- Shade 33.0 → 26.6 ms (−19%, mean of 5 alternated runs each) at 1788 × 1118 with the quasar look. Pictures change by 0.07–0.22/255
  on average, 3/255 at most, from 9° above the disc to nearly face on.

## Iteration 17 (feature): the jets' polarisation
- In the radio view with polarisation on, the jets' synchrotron light now carries its polarisation, from the field the model already
  implies: along the jet, wound into a helix by the turning field lines, B_φ/B_p = −Ω_F R (Blandford & Znajek 1977). Its direction at
  the camera comes from the same Walker–Penrose transport as the hot flow's. Degree: (s+1)/(s+7/3) = 75% where a jet is thin to its own
  light, ~10% at right angles where it is opaque (Pacholczyk 1970), blended by its optical depth across its width.
- M87*-like (φ = 47): near the base, where Ω_F R < 1 and the field runs along the jet, the E-vectors lie across it, strongly polarised.
  Quasar (φ = 47): opaque at 230 GHz, so short ticks. (shots/19-jet-polarisation.png)
- Not yet: Faraday rotation and depolarisation by the gas in front; the blend between thin and thick is per sample, not solved.

## Iteration 18 (performance): the radio view skips work that gives no light
- The radio view traces every ray again every frame. Two things cost there for nothing: the polarisation's transport (two changes of
  frame and the Walker–Penrose constant) at every sample, even where the gas gives no light; and thermal synchrotron's Bessel function
  where exp(−1.89 x^⅓) is below 10⁻¹⁷ (x > 10⁴; the old cut was 3×10⁵, at 10⁻¹²⁷). In M87*'s preset the hot flow is mostly the latter.
- Trace at 1200 × 1200: M87* preset 73.7 → 49.7 ms (−33%), M87*-like with the new jets 53.5 → 40.4 ms (−24%), 3 alternated runs each.
  Renders are deterministic; 62 of 360,000 pixels change in the preset, 1 in the jet case.

## Iteration 19 (feature): the corona flickers with the simulated inflow, and the disc echoes it
- The fluid simulation's inflow at its inner edge, Ṁ = −2πr⟨Σ v_r⟩ (measured each frame with the rings' means), varies by ~44% rms on
  ~10 M timescales in the quasar setting: its MRI-like turbulence, nothing put in. The corona is powered by the gas reaching the hole,
  so its light follows that inflow (the usual assumption of propagating-fluctuation models: Lyubarskii 1997; Arévalo & Uttley 2006).
- Each bit of disc it lights sees the corona as it was one light-travel time earlier: the light from the disc left it `when` ago, and
  came from the corona (10 M above the hole) before that. So the disc's corona-heated part brightens and fades in rings spreading out,
  the far side later: reverberation (Blandford & McKee 1982), from light's speed alone. History: 64 slots back from now, each the mean
  over its width (2.2 × the disc's size / 63 apart).
- In the picture it is subtle (~1/255 between frames 6 M apart; 0.07/255 with no corona), as it should be: reprocessed optical
  variability is far smaller than the X-rays'. shots/20-reverberation.png: a frame, and the change over 6 M ×4, showing the echo rings.

## Iteration 20 (performance): the corona's history by halving
- Iteration 19's echo table looked up the inflow record 512 times a frame by a linear search from the end (up to 8192 entries), and
  averaged the last 600 M with a filter each time: 0.90 ms of CPU a frame, measured. Now a binary search (the record is in time
  order) and one backwards sum a frame: 0.022 ms. Same results (checked on the same 8192-entry record).
- Also measured where the highest-detail gas map's ~18 ms goes, by leaving each part out: almost all of it is the column bake itself;
  the mipmaps and the light map are each within noise. (These timings are rough: another program was using the GPU at the time.)
  That is the next performance target.

## Iteration 21 (feature): the jets carry the inflow's flicker outward
- With the hole's flux held, the jets' power follows the gas reaching it (P = η Ṁc², Tchekhovskoy et al. 2011), so it varies with
  the simulated inflow (~44% rms on ~10 M). The plasma at height z left the hole z/β before its light left it, and that light
  left −T ago (the ray's own clock): so each bit of jet shines with the power the hole had when that plasma left. Brighter and fainter
  stretches move up the jet at its speed, seen with light's delays: the internal-shock picture of jet knots (Rees 1978; Spada et al.
  2001), from nothing but the flow and the delays.
- Done at shading time (the traced rays keep the jets' light and its emission-weighted age, in Rec's spare half), so it changes every
  frame with the camera still. A second, coarser history table (64 slots, 2000 M back: as far as the record goes) for the jets.
- Between moments 60 M apart (M = 10⁸ Suns, flux 47): the jet's lower part brightens by 12–33% while its base is back to where it
  was. shots/21-jet-knots.png: the two moments and their ratio. Variations far up the jet (older than the record) are left at the mean.

## Iteration 22 (performance): the big clumps looked up every 4th height
- The highest-detail gas map (1536 × 1024 × 64) is made of up to 8 noise lookups a cell, each a blend of two blur levels. The big
  clumps change with height five times more slowly than the small eddies (1/16 against 1/3.2 of the noise per H), so they are now
  looked up every 4th height and interpolated between; the small eddies still at every height.
- Gas map at 1788 × 1118, detail 3, quasar settings (3 alternated pairs; another program was using the GPU, so noisy):
  medians 19.5 → 12.4 ms (−36%). Picture: mean change 0.06/255, 99th percentile 1/255, at most 2/255.

## Side task: the slingshot (G) round big discs
- Before: the closest approach was 0.66 × the disc's edge + 3 M and the start 2.2 × that, so with a 1000 M disc it started 1459 M out,
  aimed to pass 663 M from the hole, and fell at the small-disc pace: after 2 minutes it had come in 36 M.
- Now: closest approach at most 25 M (23.4 M measured), start 1.3 × the edge (the whole disc in view). Far out time runs faster, ~3 s
  for each halving of r (∝ r^1.5, the free fall's own time there; inside 50 M the old pace). Any orbit crosses the plane within twice
  its closest approach, so round a disc bigger than ~42 M it goes through the thin disc, in and out; inside the gas (|z| < 4 H at most)
  time runs 8× faster, so each crossing is ~0.5 s of glow, not 5 s. Edge 1000: in through the disc at 20 s, out at 48 s, handed back at
  49 s. Discs up to ~33 M: unchanged, to the frame. The path is the same at 30, 60 and 240 fps (closest 23.39 M each).
- `--slingpath seconds [--fps N]` prints the path. shots/22-slingshot-big-disc.png: 0.3, 4, 8, 14, 20 (in the disc), 30, 38, 47 s.

## Iteration 23 (feature): Faraday rotation in the radio view
- The hot flow's thermal electrons turn the plane of polarisation of light crossing them: ρ_V = 4.73×10⁴ n B∥ f(Θ)/ν'² per cm in
  the flow's frame (the cold-plasma rotation measure, 0.81 rad m⁻² per cm⁻³ μG pc), reduced for relativistic electrons by
  f = K₀(1/Θ)/K₂(1/Θ) ≈ ln(1.12Θ)/2Θ² (Shcherbakov 2008; Dexter 2016). B∥ is the field along the light in the flow's frame. In the
  disc flow and the jet sheath; not in the BZ jets' power-law electrons (relativistic: far less).
- Light from each sample is turned by all the plasma between it and the camera; a turn of more than about a radian within one step
  depolarises its own parts (Burn 1966: by sin(Δ/2)/(Δ/2)). Nothing is set by hand: it follows from n, B and Θ already there.
- M87* preset at 230 GHz (400 × 400): net polarisation 1.4% → 1.0%, pixel-mean 34.4% → 32.2%, the EVPA pattern about the same.
  Modest, as the EHT found for M87* (much of its observed rotation is thought to come from further out than this model reaches).
- Bug found on the way: the rays run backwards, so −u·k is negative; a sign test threw every sample away. Fixed with |u·k|.

## Iteration 24 (performance): where shading's time goes (no change kept)
- Quasar settings, 1788 × 1118, detail 3: shading ~26 ms, tracing ~19 ms, gas map ~12 ms. Shading runs every frame, so it is the target.
- Leaving parts out: the sub-grid turbulence (eddy()) is ~60% of shading (26 → 11–12 ms without it). Within it, its texture read is
  ~5 ms and the eddies' length along the ray ~3 ms; the corona's echo, the eddies' displacement of the gas and the node count each
  make no clear difference.
- Tried, measured (3 alternated pairs each) and dropped: the length along the ray once per node interval instead of per sample (same
  picture, no clear gain); the generation choice in registers instead of a small array (same picture, no clear gain); one eddy value
  for each pair of samples (~10% faster, but the picture changes by up to 7/255: not worth it).
- Benchmark noise between runs is ±15–40% on this machine, which hides gains under ~10%. Next: a steadier benchmark (many frames,
  median) before more of these.

## Iteration 25 (feature): the disc's spectrum, and how bright it would look
- New KerrPhysics DiscSpectrum: L_ν as the sum of the thin disc's rings, each a black body at the temperature its flux gives (Page &
  Thorne 1974 reaching the ISCO, with the inner edge's torque; the Newtonian thin disc from a hot flow's edge; scaled down past
  Eddington's limit as the state is), out to where it turns self-gravitating. From it, the absolute AB magnitude at 4400 Å (B band).
- Tests: the spectrum integrates back to the rings' light (to 1%); between the inner and outer peaks it rises as ν^⅓ (Lynden-Bell
  1969; Shakura & Sunyaev 1973); more gas, brighter; none, no disc.
- The readout shows it. The simulation isn't told where any line is drawn; for comparison, optical surveys long called a nucleus a
  quasar if brighter than M_B ≈ −23 (Schmidt & Green 1983; their cosmology and filter differ a little). What comes out, spin 0.9:

  | Hole (Suns) | Gas (Suns a year) | M_4400 (AB) |
  |---|---|---|
  | 10⁸ | 0.05 | disc truncated far out: no blue light to speak of |
  | 10⁸ | 0.5 | −22.2 |
  | 10⁸ | 2 | −23.2 |
  | 10⁷ | 0.05 | −19.0 (a Seyfert nucleus's range) |
  | 10⁹ | 5 | −25.5 |

  The disc alone, with no colour correction and averaged over directions, as thin-disc fits to quasars use (Laor & Netzer 1989).

## Iteration 26 (performance): a steadier benchmark; one more idea dropped
- `--shadebench N`: shading alone, N frames in a row, reporting the median, quartiles and minimum. With nothing else on the GPU the
  median holds within a few per cent; with the app open (it was, showing the bright quasar) frames vary by 2–10×, and only the
  minimum is worth comparing.
- Tried: leaving out the sub-grid eddies' texture read wherever they would change the density by under 3% rms. Fastest of 60 frames,
  3 alternated pairs: 18.2–19.8 ms before, 19.1 ms at best after. No gain worth its change to the picture: dropped.
- Where this leaves the target: the app held 30 fps with the quasar settings (iteration 12), and the changes since have been
  neutral or faster (18, 20, 22). The remaining big cost is the sub-grid eddies (~60% of shading), which are the picture's fine
  detail; cutting them would cost realism the loop is meant to keep.

## Iteration 27 (feature): the fluid's gravity gives Kerr's epicycles and shear
- The 2-D fluid's pseudo-Newtonian force (1/(r^{2−β}(r − r_h)^β), β set by the ISCO) had κ²/Ω² up to 5× Kerr's near the hole
  (a = 0.9, r ≈ 1.5 r_isco: 0.57 against 0.18), so the inner disc was far stiffer against radial motion than a real one.
- New default (Settings `epicycles`): in a Newtonian disc κ²/Ω² = d ln(r³g)/d ln r, so asking for Kerr's κ²/Ω² = 1 − 6/r + 8a r^{−3/2}
  − 3a²/r² (Okazaki, Kato & Fukue 1987) gives g = e^{F}/r², F = 6/r − (16/3)a r^{−3/2} + (3/2)a²/r², in closed form. The ISCO, the
  shear d ln Ω/d ln r and κ/Ω are then exactly Kerr's at every radius. The cost: a Newtonian force can't also give Kerr's Ω, and its
  orbits near the hole run fast by e^{F/2} (1.6× at the ISCO for a = 0, 2.5× for a = 0.9; the old force's 1.5× and 1.6×).
- Checks: the field-winding test still matches the exact solution (within 2%, at most at the inner edge); the quasar setting's inflow
  still flickers by itself, 41% rms (was 44%). The emergent-vortex run (nothing stirred, no viscosity, no field): anticyclones form at the
  inner edge by 800 M (about 1000 M before), merge and drift to r ≈ 6; the oldest has lived 13.2 orbits of the flow's own Ω by 1600 M,
  which is ~9.4 orbits of Kerr's at that radius (the flow's orbits there run 1.41× fast).

## Iteration 28 (performance): the old gravity back as the default, for the gas's speed
- Measured after iteration 27: with the quasar settings (spin 0.9) the exact-epicycle gravity makes the gas's steps 2.5× shorter
  (mean dt 0.0060 M against 0.0149 M; 200 M of flow in 226 s against 58 s). Its orbits near the hole run fast, and the step follows
  the fastest signal there. At spin 0 the difference is 8% (0.0403 against 0.0438 M).
- The app gives the gas a fixed share of each frame, so the picture's frame rate doesn't change, but the gas would evolve 2.5× slower.
  `epicycles` is now off by default (the gas back at full speed) and stays a setting, for runs where the inner disc's waves and
  vortices are the point (iteration 27's vortex test used it).

## Iteration 29 (feature, not kept): slim discs thicker than 0.15
- Fed past Eddington's limit a disc turns slim, H/R ≈ 0.3 (Abramowicz et al. 1988); Accretion.thickness asks for that, but the app caps
  it at 0.15. Tried raising the cap to 0.3: rendered from 60° above a 10⁸-Sun hole fed 30 Suns a year, the 0.3 disc shows radial
  spokes round the centre that are not there at 0.15 (shots/23-slim-disc-0.15-vs-0.3.png). The gas map's vertical model (±4 H in 64
  heights, clumps sized for a thin disc) was not built for that, so the cap stays at 0.15 until it is.
- Also found: stills (--render) don't apply the settings' physics step that sets the thickness, light and edge from the gas supply
  (`sane`); the app does. Renders with --look must set those themselves.
- Also added (unverified): BH_FPSLOG prints the app's frame rate every 2 s. Launched from here the app printed nothing in 40 s,
  probably because its window wasn't being drawn.

## Improvements, 1: the gas supply now really sets the disc's thickness and edge (bug fix)
- `Settings.sane` worked out the thickness (Accretion.thickness) and the self-gravity edge from the supply, then its last line
  clamped `self.height` and `self.edge` (the sliders' values) back over them. So since those were added, the slider, not the physics,
  had set the thickness the renderer was given (HR, the cap on the radial profile HPEAK), in the app and in stills alike; and the edge
  never moved in to where the disc turns self-gravitating. Now it clamps what the supply set.
- 10⁸ Suns: 0.2 Suns a year now gives H/R 0.087 (it was the slider's 0.03); 0.5 and more reach the renderer's cap, 0.15. The quasar's
  inner disc is thicker, and from 20° above the plane it hides most of the shadow (shots/24-quasar-thickness-from-supply.png).
- Correction to iteration 29's note: stills do apply `sane`. It was this bug that made their thickness the slider's.

## Improvements, 2: the app's frame rate, measured (BH_FPSLOG)
- `open --env BH_FPSLOG=1 --stdout FILE "Black Hole.app"` now prints a startup line, then the frame rate, GPU time and live resolution
  every 2 s while the window draws (nothing while it is hidden: an occluded window isn't drawn).
- The bright quasar (10⁹ Suns, 5 Suns a year, spin 0.9, 1000 M disc, gas detail 3), after the thickness fix, with the user's
  preferences (frame budget 11 ms, 60 fps target): 32 fps at 1788 × 1118 while starting, then 30–60 fps at the live view's
  640 × 400, GPU 9.7–15.7 ms a frame, of it the gas 3–7 ms. The 30 fps goal holds. The low live resolution is the 11 ms budget
  (the default is 28 ms), which trades resolution for frame rate.

## Improvements, 3: the real-black-hole presets show again
- The presets set mass, spin and the measured feeding but left the gas supply on, so with a supply set (the quasar's 5 Suns a year)
  the physics overrode them: the hot flows came out millions of times too dense and Gaia BH3, which has no gas, got a disc. Choosing
  a preset now turns the supply off. (It had been hidden by the bug fixed in "Improvements, 1", which kept the supply from acting fully.)
- Gaia BH3 (nothing falling in) gets no disc at all: optical depth 0, and the plunging gas's depth now scales with the disc's when that
  is under 1 (unchanged for every disc of depth ≥ 1).
- The radio presets' white level is each ring's measured brightness temperature, T_b = S c²/(2kν²Ω) from the EHT's flux and ring size
  (M87* 0.5 Jy, 42 µas → 8×10⁹ K; Sgr A* 2.4 Jy, 51.8 µas → 2.6×10¹⁰ K), in place of 5×10⁹ K by eye for both.
- New: `--preset NAME` for stills, applied the same way as the menu. shots/25-presets.png: all five from the bright-quasar settings.
- Still wrong: Sgr A*'s 230 GHz emission is far too extended (bright out to several ring radii); its hot flow's density profile needs
  checking against the EHT's models.

## Improvements, 4: the radio presets' densities fitted to the measured 230 GHz flux
- New `--flux` (with `--preset`): the radio picture's total flux, S = Σ (2kν²/c²) T_b dΩ, with each pixel's solid angle at the source's
  distance. `--ne0` and `--rhigh` override the preset's, to fit them.
- As the EHT's own model libraries do, the density is set so the picture's flux is the measured one. Before: M87* gave 0.11 Jy
  (measured 0.5), Sgr A* 5.1 Jy (measured 2.4). Fitted: M87* n_e0 2.4×10⁶ → 0.498 Jy; Sgr A* 1.9×10⁷ → 2.41 Jy.
- Tried R_high = 160 for Sgr A* (the EHT's favoured MAD models, 2022 paper V): in this model the electrons are then so cold that 2.4 Jy
  needs n_e0 7×10⁹, and the whole flow turns opaque. That's the model's limit (its plasma β is fixed, where MAD flows have β ≲ 1 and
  R_high barely matters), so Sgr A* keeps R_high = 10, which paper V also allows.
- Sgr A*'s glow is now a ring with fainter emission round it (shots/26-radio-flux-fitted.png), no longer a white blob.

## Improvements, 5 (feature): the flux on the hole follows from the gas (item 1)
- The slider is now the flux the infalling gas carries; how much of it reaches the hole is physics (KerrPhysics Jet.holeFlux). A thin,
  turbulent disc drags field in at v_r ≈ α(H/R)²v_K while it slips out through η = αH²Ω/Pm, so the lines bend in by only
  B_r/B_z ≈ Pm·H/R and it brings in about H/R of the flux (Lubow, Papaloizou & Pringle 1994; Pm ≈ 1: Guan & Gammie 2009). A hot,
  thick flow brings in all of it (Narayan, Igumenshchev & Abramowicz 2003), up to the MAD limit, φ ≈ 47.
- Given the most flux the gas could carry, spin 0.9: a quasar (10⁸ or 10⁹ Suns, ~10% Eddington, inner H/R 0.22) gets φ 10 on the
  hole and jets of 4% of Ṁc², about a quarter of its disc's light; a starved hole (10⁸ Suns, 10⁻⁴ Suns a year, hot flow) gets φ 47
  and jets of 90% of Ṁc². Radio loudness falling as the feeding rate rises is what's observed (Ho 2002; Sikora, Stawarz & Lasota
  2007), and nothing in the code says so.
- The readout shows the flux on the hole and what the gas carried. 123 tests (1 new).
- Not modelled: a truncated disc (hot inside, thin outside) is treated as a hot flow, though its thin outer part would carry little
  flux in; and flux that builds up on the hole over time (here it's the steady state).

## Improvements, 6 (feature): the corona's strength from how bright the disc is (item 2)
- With a gas supply, the share of the disc's heating that comes from its corona is no longer the "Shadows" slider (0.8 × 0.6 = 48% by
  default) but follows from the Eddington ratio λ:
  - the corona's share of the light, f = 4.7 / K_X, from the hard X-ray bolometric correction K_X = 7.51 [1 + (λ/0.05)^0.61]
    (Duras et al. 2020, eq. 6, table 3; 0.31 dex scatter) over a Γ ≈ 2 spectrum from 0.1 keV to a ~200 keV cutoff (Ricci et al. 2018):
    46% at λ 0.01, 25% at 0.1, 9% at 1;
  - half of it shines down on the disc and ~85% is absorbed (George & Fabian 1991), so it heats the disc 26%, 12% and 4%.
- So a quasar's cloud shadows and its echoes of the corona's flicker are fainter than before (12% at λ ≈ 0.1 against 48%). The panel
  shows the share in place of the slider. 124 tests (1 new).

## Improvements, 7 (performance): the inner rings step more often than the outer (item 4)
- Every ring used to step at the innermost ring's rate, though that falls steeply outward (with the Kerr-epicycle gravity: 82 steps/M at
  the inner edge, 4.7 at r 6, 0.7 at r 18). Now the inner rings below a split j step k times for each step of the outer ones; j and k
  (2–16) are chosen from the measured per-ring rates to cost least (`--rates` prints them).
- No boundary is frozen or guessed: each side steps with a margin of rings past the split (the outer 8 in, the inner 4k + 4 out, rounded
  to 8) wide enough that what its edge gets wrong can't reach the rings it keeps, two rings a stage; the outer rings are then copied
  into place. Not refluxed, so mass across the split isn't conserved exactly.
- 200 M of flow, quasar settings (wall time, ~1 s of it starting up): standard gravity 8.4 → 5.3 s (split at ring 72, 4×); Kerr-epicycle
  gravity 14.7 → 7.3 s (ring 56, 4×). The accurate gravity now costs 1.4× the standard, not 2.5×, and less than the standard did
  before. `BH_NOSUB=1` turns the split off.
- Checked: the field-winding test is unchanged; with no stirring or field, the mean Σ by radius agrees with the unsplit run within
  0.1–0.4% at every radius (the split's included) and the inflow to 4 figures. 124 tests pass.

## Improvements, 8 (feature): slim discs, up to H/R 0.3, with an empty funnel over the hole (item 5)
- The cap on the disc's thickness is 0.3 (was 0.15), as slim discs fed near or past Eddington's rate reach (Abramowicz et al. 1988), in
  the physics (Settings.sane) and the panel's slider.
- Iteration 29's radial spokes came from the gas reaching up over the hole: the model's gas goes to 4H, and at H/R 0.3 that is 1.2 r,
  right over the axis, where the disc's azimuth stops meaning anything. The simulations of such discs find a funnel along the axis
  all but empty of gas, within ~30–40° of it (Sądowski et al. 2015; Sądowski & Narayan 2016): the gas now fades out between 40° and
  30° from the axis. A thin disc (4H < 0.6 r for H/R ≤ 0.15) is unchanged.
- shots/27-slim-disc-funnel.png: 10⁸ Suns fed 30 Suns a year, H/R 0.3, from 60° above (the hole at the bottom of the funnel, no spokes)
  and from 17° (an opaque wall: edge-on, a slim disc hides the hole).
- The bright quasar (10⁹ Suns, 5 Suns a year) now has its own thickness, 0.22, not the old cap's 0.15
  (shots/28-quasar-thickness-0.15-vs-0.22.png); the trace costs the same (3.5 ms against 3.6 ms at 900 × 560).

## Improvements, 9 (feature, physics and readout only): winds past Eddington's rate (item 6)
- New KerrPhysics Wind. Inside the spherization radius r_sph = ½ Ṁc²/L_Edd r_g (where the light given out would pass Eddington's limit)
  the light lifts gas off each ring to keep it at the limit, so (r − r_in)/r_sph of the supply is lost by r (Shakura & Sunyaev 1973;
  Poutanen et al. 2007). It leaves at about the escape speed from r_sph, through the band between the disc's surface (3H) and the empty
  funnel (35° from the axis), as ionised hydrogen. A quasar (~10% of Eddington's luminosity) has none: r_sph is inside its ISCO.
- Tried first: drawing it as a faint glow of disc light its electrons scatter (single scattering). Wrong: its Thomson depth beyond r_sph
  is 40–140 for 10–100 Suns a year onto 10⁸ Suns, not ≲ 1. The wind is opaque, as Poutanen et al. find: its light comes out from a
  photosphere at r_ph = τ(r_sph) r_sph ∝ ṁ^{3/2} (their scaling, from τ(r_sph) ∝ ṁ^½), hiding the disc but down the funnel. 10⁸ Suns
  fed 100 Suns a year: 32,000 M at 4,200 K; 400 Suns a year: 250,000 M at 1,500 K.
- The readout gives r_sph, r_ph and its temperature. Not drawn: an opaque wind dims everything behind it, the disc's light included,
  which is shaded in a later pass from the stored ray pieces; that needs the pieces to carry the wind's depth. Next for this item.
- 127 tests (3 new: r_sph, no wind for a quasar, Ṁ/M scaling, r_ph ∝ ṁ^{3/2}).

## Improvements, 10 (performance, no change kept): where the fine turbulence's cost really is (item 13)
- Bright quasar, 1788 × 1118, shading alone (`--shadebench 40`, GPU otherwise idle): 14.0 ms with the fine turbulence, 6.7 ms without
  (fray = 0). But eddy() itself is not that 7 ms:
  - one random pick shared by the SIMD group (coherent mip level and generation reads): 14.0 ms, unchanged;
  - its 3-D texture read replaced by arithmetic: 14.0 ms, unchanged;
  - eddy() returning 0 at once, the setting left on: 14.5–16 ms, unchanged.
- The cost is what the setting turns on elsewhere: spreading a pixel's samples over 3 × 3 pixels (`spread`), so that flat eddies cut at
  a slant don't show as rows of slices. Cheaper would mean those artefacts back, so nothing is kept. The earlier "eddy() is 60% of
  shading" was this, misattributed.

## Improvements, 11: drawing the opaque wind, looked at and not done (item 6, continued)
- Its photosphere is 30,000–250,000 M out (10⁸ Suns fed 100–400 Suns a year), far past the 1000 M scene and the furthest the camera
  can fly (~1.6 × the disc's edge). The camera is always deep inside the wind (τ ~ 40–140 at r_sph), so drawn honestly the view
  would be diffuse glow, with the disc hidden, whenever a hole is fed past Eddington's rate. Drawing it as the faint scattering glow
  it isn't would be wrong (iteration 9).
- What is worth drawing is the view from outside: a ball at T_ph, with the hole seen only down the funnel, pole-on. That needs a
  distant-view mode (camera beyond r_ph, the disc and hole as a small source inside it). Left for later; the readout states it.

## 3-D gas, step 1 (feature, opt-in, test only): a shearing-box MHD solver that grows the MRI by itself
- MHD3D.swift (Metal source inside it, compiled on its own; not in the app's picture yet): isothermal ideal MHD in the frame turning
  with the orbit, Coriolis and tide, so the shear −qΩx ŷ is an exact steady state (Hawley, Gammie & Balbus 1995); MC-limited finite
  volumes with Rusanov fluxes and Heun steps; ∇·B held down by mixed GLM cleaning (Dedner et al. 2002; Mignone & Tzeferacos 2010);
  shearing-periodic in x, periodic in y and z.
- `--mritest`: one mode of a vertical field, seeded at 10⁻⁴, its growth fitted from the rms of B_x against Balbus & Hawley's (1991)
  dispersion relation:
  - fastest mode (ω_A² = 15/16 Ω²), 64 cells a wavelength: 0.746 Ω against 0.750 Ω (−0.5%);
  - v_A = 0.10: 0.680 Ω against 0.677 Ω (+0.5%);
  - fastest mode, 32 cells a wavelength: 0.740 Ω (−1.3%).
  |∇·B| dx/|B| stays ~10⁻⁷.
- Next: a 3-D box left to go nonlinear (net vertical flux, and zero net flux), its saturated stress α against Hawley et al. 1995 and
  later work; then a global inner-disc grid to feed the renderer, behind a switch that is off by default.

## 3-D gas, step 2 (feature, opt-in, test only): the MRI goes nonlinear and stays turbulent
- `--mriturb [--orbits N]`: box 1 × 4 × 1 H, 32 cells an H (32 × 128 × 32), net vertical field at β = 400, 1% velocity noise.
  The time step is now reset every 50 steps (the first run blew up at orbit 3: one step size per quarter orbit can't follow speeds
  that double within it as the channel flows grow). `--mritest` unchanged (−0.5%, +0.5%, −1.3%).
- Grows by orbit 3 and keeps going to orbit 30, in bursts: recurrent channel flows that break down and re-form every few orbits, as
  net-vertical-flux boxes do (Hawley, Gammie & Balbus 1995; Sano et al. 2004).
- Mean over orbits 10–30, in units of the gas pressure: α = 0.42 (Maxwell 0.31, Reynolds 0.11).
  - Maxwell/Reynolds 2.8; published ≈ 3–4 (Hawley, Gammie & Balbus 1995).
  - α_mag = −B_xB_y/(B²/2) = 0.58; published ≈ 0.4–0.5 (Hawley, Guan & Krolik 2011).
  Both near, not on, the published values; the large burst-to-burst swings in 20 orbits of one box leave each about ±20% uncertain
  (my estimate, from the scatter in the table), and the Rusanov fluxes are diffusive, which favours the channel modes.
- Cost: 30 orbits of 131k cells took 4 minutes of GPU. The global grid for the app will need to be far coarser per H, or advanced
  much more cheaply per cell: the next (performance) step.

## 3-D gas, step 3 (performance): a magnetisation floor, 8.5× faster
- `--mribench`: one step (two stages) of the 32 × 128 × 32 box takes 0.36 ms, ~360 M cell updates a second. So the solver wasn't
  slow; the step count was. Counting steps: at the channel flows' peaks they drain cells to ρ ≈ 3 × 10⁻³, v_A reaches ~20 c_s, and
  one orbit took 214,000 steps instead of ~1,200.
- Fix, as global MHD codes do (a floor on b²/ρ: McKinney & Gammie 2004): mass is added, at the gas's own velocity, where v_A would
  pass 10 c_s (`vAmax`; `BH_VAMAX` overrides it in --mriturb).
- 30 orbits: 99,000 steps, 28 s of GPU (was 248 s). Mean over orbits 10–30: α 0.41 (was 0.42), Maxwell/Reynolds 2.9 (2.8),
  α_mag 0.64 (0.58) — within the run-to-run scatter. The floor added 6.6% to the box's mass over 30 orbits, all during the bursts.
  `--mritest` unchanged (the floor never acts there).

## 3-D gas, step 4 (feature, opt-in, test only): a global 3-D disc ring, the MRI growing inside-out
- MHDDisc.swift, `--mridisc`: cylinders (r, φ, z), r 6–18 M, a quarter of the orbit, 1 H high at r = 10 (H/r = 0.1), 96 × 64 × 32.
  Paczyński–Wiita gravity (ISCO at 6 M), unstratified and isothermal, a uniform vertical field: the standard global MRI set-up
  (Hawley 2001; Sorathia et al. 2012). The step 1 scheme, with face-area weights so angular momentum is conserved to rounding.
  Uniform density on circular orbits is an exact equilibrium of the discrete equations.
- The MRI grows from 10⁻⁴ c_s noise, inside-out (Ω is larger further in): r = 7 saturates by 1.4 orbits (of r = 10), r = 10 by
  1.8, r = 12 by 2.3, r = 15 by 2.8, each band then stirred by the turbulence arriving from inside.
- Each radius's growth, fitted only in its own linear stage, against Balbus & Hawley's fastest rate for the local shear of this
  gravity (q = ½ + r/(r − 2), steeper than Keplerian's 1.5), fastest mode spanning the height:
  - r = 7 (q 1.90): 0.932 Ω against 0.949 Ω (−1.8%), 8 points;
  - r = 8.5 (q 1.81): 0.788 against 0.869 (−9%), 4 points; r = 10 (q 1.75): 0.684 against 0.875 (−22%), 5 points.
  Further out the clean stage is short before the turbulence from inside arrives, so the fits include the slower modes the noise
  also seeds: low, as that predicts. With the fastest mode at 8 cells a wavelength instead of 32 the growth falls ~45% short:
  the scheme needs ≥ 16 cells across the fastest wavelength.
- Cost: 2.5 orbits at r = 10 (400 M), 9,400 steps, 4 s.
- Next (performance): orbital advection (FARGO) for the global ring: the step is set by v_φ crossing the inner cells.

## 3-D gas, step 5 (performance, not kept): orbital advection for the global ring
- Tried FARGO as Athena does it for MHD (Masset 2000; Stone & Gardiner 2010): φ-fluxes relative to each ring's circular orbit,
  then the ring shifted by Ω(r) dt, whole cells exactly and the fraction by an MC remap. It would cut the step count ~3.4× (the step
  is set by v_φ crossing the inner cells: rate 4.4 → 1.3 per M).
- Unmagnetised, it holds the equilibrium exactly. Magnetised, it blows up within ~100 steps at the inner edge (any r_in: 6, 6.5, 7).
  Found and fixed one real error on the way: the shift also carries B_φ and ψ, which have no such transport in their equations;
  their φ-fluxes now give it back. It still blew up: B_φ builds up at the innermost ring to ~10× B_z, fed through the zero-gradient
  inner boundary, which without FARGO the heavy φ-dissipation (Rusanov with |v_φ| ~ 0.6) was hiding. Smaller steps (CFL 0.15)
  only slow it (307,000 steps).
- Reverted to step 4. Needed first: a proper inner boundary for the field (e.g. a buffer zone, or B_φ and v_r ≤ 0 outflow
  conditions as global codes use), then FARGO again.
- Also found: step 4's per-radius growth fits are fragile. Recompiling the shader with terms that are exactly zero changed fast-math
  rounding, and the fits moved by up to ±8% (r = 7: 0.932 → 1.004 Ω; r = 8.5 lost its clean stage). The reverted solver reproduces
  step 4 exactly, run to run. The fits need more points (finer output, a quieter seed) before they're a test.

## 3-D gas, step 6 (feature): wave-damping zones at the ring's edges, and a sturdier growth test
- Damping zones 1 M wide at both radial edges (de Val-Borro et al. 2006; for global MHD discs, Fromang & Nelson 2006): everything
  relaxed towards the equilibrium disc, dx/dt = −(x − x₀) R(r)/τ, R a parabola from 0 to 1 at the edge, τ the orbit at that edge,
  done implicitly. (`BH_ZONE` sets the width; 0 turns them off.)
- The test now seeds one vertical mode (k = 2π/L_z, as the box test does) instead of noise, sampled every 1/32 orbit, and each radius
  is compared with Balbus & Hawley's rate for that mode at its own Ω and shear. Fits now use 17–45 points (were 4–9):

  | r | q | measured | predicted | with zones | without |
  |---|---|---|---|---|---|
  | 8 | 1.83 | 0.798 Ω | 0.856 Ω | −6.7% | −9.2% |
  | 10 | 1.75 | 0.798 Ω | 0.875 Ω | −8.8% | −9.3% |
  | 12 | 1.70 | 0.723 Ω | 0.766 Ω | −5.7% | −5.6% |
  | 14 | 1.67 | 0.382 Ω | 0.319 Ω | +19.6% | +17.0% |

  At 32 cells a wavelength the box test was −1.3%; here 6–9% low at r = 8–12. Likely the global part (the mode's growth differs
  with radius, so a radial wavenumber builds up as it grows, and dr = 0.125 resolves it less well than dz does the vertical one).
  At r = 14 the seeded mode grows slowly and field arriving from inside, where it grows faster, adds to it: too fast.
- Next (performance): orbital advection again, now with the damping zones at the inner edge.

## 3-D gas, step 7 (performance): orbital advection, now stable
- Step 5's FARGO (φ-fluxes relative to each ring's orbit, the ring shifted by Ω dt; B_φ's and ψ's spurious transport cancelled in
  their fluxes) re-applied on top of step 6's damping zones: it now runs. On by default; `BH_NOFARGO` turns it off. So the damping
  zones were what it needed: the inner edge's B_φ runaway doesn't start.
- Same physics: growth with/without, r = 8: 0.798/0.798 Ω; r = 10: 0.806/0.790; r = 12: 0.721/0.723. (r = 14, where the seeded mode
  is slow and field from inside dominates, moves: +33% against +18%.)
- Steps for 2.5 orbits (of r = 10): 7,921 against 9,774. In the quiet first orbit 725 against 2,310 (3.2× fewer, as the rates
  predicted); once turbulent, 7,196 against 7,464 (4%): then the fast magnetosonic speed across the thin vertical cells (dz = H/32,
  against dr = H/8 and r dφ ≈ H/4) sets the step. Wall time 4.2 → 3.8 s (the shift costs a pass).
- So the next gain is in the grid's shape, not the scheme: the vertical cells are 4–8× thinner than the others.

## 3-D gas, step 8 (feature): the global ring turns turbulent; two fixes found on the way
- **Fixed, a sign error of mine in step 5's orbital advection:** the flux that was meant to cancel the shift's transport of B_φ and ψ
  had the shift's own sign, so it doubled it, and the inner ring (fastest orbit) ran away first: that, not the boundary, was what
  blew step 5 up. Corrected: `--mridisc` unchanged within 1–3%, 5,883 steps (was 7,921).
- **Fixed:** past the radial edges, the ghost cells are now the equilibrium disc at their own radius (as de Val-Borro et al. 2006 pair
  with their damping zones), not a copy of the edge cell, whose orbit is too slow for a ring further in.
- **The time step is rechecked every 10 steps** (was 50): as the MRI saturates, the fastest speed jumps ~10% within 20 steps, and a
  step that stale broke the CFL limit.
- `--mridiscturb [--orbits N]`: the ring from 10⁻³ c_s noise, β = 80 net vertical field. Turbulent from orbit 2, angular momentum
  carried outward (positive stress) everywhere. Averaged over φ, z and orbits 3–8 (of r = 10):

  | r | α | Maxwell | Reynolds | Maxwell/Reynolds | α_mag |
  |---|---|---|---|---|---|
  | 7.5–9.5 | 0.32 | 0.165 | 0.156 | 1.1 | 0.64 |
  | 9.5–12 | 0.30 | 0.163 | 0.135 | 1.2 | 0.71 |
  | 12–15.5 | 0.21 | 0.125 | 0.079 | 1.6 | 0.73 |

  Published global runs: Maxwell/Reynolds ≈ 3–4 and α_mag ≈ 0.4 once resolved (Sorathia et al. 2012; Hawley, Guan & Krolik 2011).
  So the Reynolds stress is ~2–3× too strong. Likely causes, untested: the radial cells (H/8) are coarse for the turbulence's radial
  scales; a few per cent disturbance remains in the innermost ring; and 5 orbits of averaging over bursts.
- Cost: 8 orbits of r = 10 (1,270 M), 25,800 steps, 18 s.
- Next (performance): more even cells (radial resolution up, vertical down), which also tests the resolution explanation above.

## 3-D gas, step 9 (performance, no gain): more even cells, and what they show
- The time step now uses the sum of the three directions' Courant numbers, the condition for an unsplit scheme (was the largest
  one). Even grids, where all three are alike, blew up in 10–20 steps without it. On the default grid (z-dominated) it costs 35% more
  steps (34,700 against 25,800 for 8 orbits); `--mridisc` unchanged within 1%.
- `BH_GRID "nr,nφ,nz"` selects the 3-D ring's grid. 8 turbulent orbits, orbits 3–8 averaged:

  | grid (cells at r = 10) | r 7.5–9.5: M/R, α_mag | 9.5–12 | 12–15.5 | time |
  |---|---|---|---|---|
  | 96 × 64 × 32 (H/8 × H/4 × H/32) | 1.0, 0.59 | 1.3, 0.68 | 1.4, 0.76 | 20 s |
  | 192 × 128 × 32 (H/16 × H/8 × H/32) | 1.1, 0.63 | 1.5, 0.72 | 1.0, 0.65 | 110 s |
  | 192 × 128 × 16 | blew up after 30 steps (not understood) | | | |

- So twice the radial and azimuthal resolution leaves Maxwell/Reynolds (~1–1.5 against the published 3–4) and α_mag (~0.6–0.7
  against ~0.4) where they were: resolution at this level isn't the explanation step 8 guessed. Still to test: the inner ring's
  remaining disturbance, a longer average, a weaker net field (β = 80 here; the published runs are mostly weaker-field), and how
  δv_φ is measured (a mean over φ at each r and z).
- No speed gain: the finer even grid costs 5.5× more. The default stays.

## 3-D gas, step 10 (feature): the ring's stress against field strength, and what isn't driving its Reynolds stress
- `BH_BETA` sets the net field (β = 2c_s²/v_A², 80 by default); `BH_AVGFROM` where the average starts.
- 16 orbits, averaged over orbits 4–16:

  | β | α (r 7.5–9.5, 9.5–12, 12–15.5) | Maxwell/Reynolds | α_mag |
  |---|---|---|---|
  | 80 | 0.28, 0.26, 0.20 | 1.2, 1.2, 1.9 | 0.62, 0.70, 0.78 |
  | 400 | 0.13, 0.10, 0.09 | 1.4, 1.3, 1.9 | 0.50, 0.54, 0.64 |

  The stress falls by 2.1–2.5× for 5× less magnetic pressure: as α ∝ β^−½ (√5 = 2.2) in net-flux runs (Hawley, Gammie & Balbus
  1995; Sano et al. 2004). α_mag moves towards the published ~0.4 with the weaker field.
- Maxwell/Reynolds stays ~1.2–1.9 either way, against ~3–4 published and 2.9 in our own shearing box (same scheme). Not the cause:
  - resolution (step 9: twice the radial and azimuthal cells, same ratios);
  - the inner edge (a damping zone 1.5 M wide, ending where the first band starts: 1.1, 1.4, 1.1, same within the ±0.2 scatter
    between reruns).
  Left to test: the scheme's dissipation in the global geometry (Rusanov, the most diffusive Riemann solver: an HLLD solver, Miyoshi
  & Kusano 2005, is the standard better one), and the π/2 wedge, which allows only m = 4, 8, … in φ.

## 3-D gas, step 11 (performance, small): the time step's scan on the GPU
- The fastest-signal scan that sets each chunk's step (every 10 steps) is now a GPU pass at the end of the chunk, an atomic max on
  the float's bits (NaN sorts above ∞, so a bad cell still shows), instead of a CPU loop over all 196,608 cells. `BH_CPURATE` brings
  the CPU loop back. Results are identical to the last digit (8 turbulent orbits, both ways).
- Saving: about 2 s of a 33 s run (the CPU loop's share); the run is GPU-bound. Timings this step are inflated: another project's
  programs were using the GPU (the same run took 20 s at step 9). Re-measure on an idle GPU.

## 3-D gas, step 12 (feature): an HLLD solver, and the right fix for orbital advection's B_φ
- **HLLD for isothermal MHD** (Mignone 2007, after Miyoshi & Kusano 2005), `BH_HLLD`: HLL state between the fast waves, ρ* and u*
  held across the Alfvén waves, the outer and central tangential states from the jump conditions; GLM sets B_n at the face, and
  orbital advection's frame is taken as a Galilean shift. MRI growth (`--mridisc`) ~1% nearer Balbus & Hawley (r = 10: −6.5%
  against −7.2%). Costs 1.75× (more steps once turbulent: less damping leaves sharper structure and higher peak speeds).
- **Orbital advection, fixed properly:** HLLD blew up within 20 steps of the noise seed, B_φ growing in the inner ring. The cause was
  step 8's cancelling flux: a central difference under Heun's steps grows the grid-scale ripples by 1 + θ⁴/4 a step (θ ≈ 0.65 at the
  inner ring); Rusanov's damping had hidden it. Now the shift leaves B_φ and ψ in place: ψ isn't carried by the flow (GLM), and
  B_φ's carriage along the orbit already comes in through the r and z fluxes, which hold the full v_φ (by ∇·B = 0). No cancelling
  flux. `--mridisc` unchanged within 0.1%.
- 8 turbulent orbits, orbits 3–8:

  | solver | Maxwell/Reynolds (r 7.5–9.5, 9.5–12, 12–15.5) | α_mag | time |
  |---|---|---|---|
  | Rusanov | 1.4, 1.5, 1.6 | 0.63, 0.72, 0.77 | 21 s |
  | HLLD | 1.0, 1.2, 1.8 | 0.57, 0.66, 0.73 | 37 s |

  So the solver isn't why the Reynolds stress is high either. Rusanov stays the default.
- **The reference, corrected.** Steps 8–10 compared with "3–4" from shearing boxes (~4–5: Hawley et al. 1995; arXiv:2105.01091).
  Global discs with vertical fields find ~3:1 and ~2:1, and note that the global Reynolds stress depends on how the mean v_φ is
  taken, so those ratios may be lower limits (arXiv:1309.6916); another global run, ~3 (arXiv:1212.1306). So the ring's 1.0–1.8
  is ~1.5–2× low against global runs, not 2–3×. Left to test: the π/2 wedge (only m = 4, 8, … in φ) and how δv_φ is taken.

## 3-D gas, step 13 (performance, not kept): each face's flux once
- `--mridiscbench`: GPU time per M of simulated time on the turbulent ring (3 orbits in, then 5 × 100 M, median). Baseline
  18–29 ms per M (another project's programs were sharing the GPU, so only back-to-back comparisons mean anything).
- Tried splitting the step into three face-flux passes (each face worked out once, written to memory) and an update pass reading them
  back: 36–42 ms against 23–29 ms, back to back. The arithmetic saved is less than the extra memory traffic (8 floats per face written
  and read). Reverted; the benchmark stays.

## 3-D gas, step 14 (feature): how much of the orbit is simulated
- `BH_WEDGE=q`: q quarters of the orbit, the cells around it scaled with it (so the same shape). 8 orbits, β = 80, orbits 3–8:

  | wedge | Maxwell/Reynolds (r 7.5–9.5, 9.5–12, 12–15.5) | α | α_mag | time |
  |---|---|---|---|---|
  | π/2 | 1.4, 1.5, 1.6 | 0.31, 0.34, 0.21 | 0.63–0.77 | 24 s |
  | π | 0.9, 1.4, 2.0 | 0.43, 0.37, 0.22 | 0.65–0.80 | 63 s |
  | 2π | 1.1, 1.7, 1.4 | 0.38, 0.38, 0.23 | 0.62–0.76 | 122 s |

  Within the run-to-run scatter (±0.3 on the ratio), so the wedge isn't the cause either. Ruled out now: resolution, the inner edge,
  the solver, the wedge. The Reynolds stress is taken as ⟨ρ v_r (v_φ − ⟨v_φ⟩_φ)⟩ at each r and z, the usual global definition.
  What's left is the setup itself: a strong net vertical field (β = 80) with no vertical gravity drives channel flows whose radial
  streams carry their own momentum flux, and global runs report lower ratios than boxes (~2–3, arXiv:1309.6916). I'm taking the
  ratio as a property of this setup, not a bug, and moving on to feeding the 3-D gas into the picture (opt-in), which is the point.

## 3-D gas, step 15 (performance): stepping it without waiting, for the app
- `advance()` waits on the GPU after every batch: fine for tests, not for a frame loop. New `tick(budget:)` queues one batch sized
  to a GPU-time budget from the last finished batch's own time per step, takes the step from that batch's GPU rate scan, and returns
  straight away; if the previous batch is still running it queues nothing (the gas runs slower, the frame isn't held). Batch encoding
  is now one function shared with `advance()`; `--mridisc` unchanged (r = 10: −7.2%).
- `--mriticks` (60 frames a second for 10 s, turbulent ring, 96 × 64 × 32, another project sharing the GPU):

  | budget | simulated | GPU a frame | steps a batch |
  |---|---|---|---|
  | 4 ms | 14.1 M a second (5.3 orbits at r = 10 a minute) | 3.9 ms | 8 |
  | 2 ms | 5.2 M a second (2.0 orbits a minute) | 2.0 ms | 3 |

  Every frame queued a batch: nothing waited. At 4 ms the turbulence grows in ~1 minute of viewing and turns over every ~10 s.

## 3-D gas, step 16 (feature): the "3-D gas (experimental)" switch
- Off by default (`deep` in the settings; panel: Gas physics → "3-D gas (experimental)"). On, the app runs the turbulent 3-D ring
  of `--mridiscturb` (r 6–18 M, Paczyński–Wiita, a quarter of the orbit, h = 0.1, β = 80) with step 15's non-blocking tick, 4 ms of
  GPU a frame, started from weak noise: the MRI grows by itself in ~2 orbits at r = 10 (about a minute of viewing).
- Before each batch, two small passes write its density, averaged through the height, over its ring's mean, into a 96 × 256 map
  (the quarter-orbit repeated). The gas map multiplies by it in place of the 2-D flow's own factor over the ring's radii; the
  2-D flow isn't touched (no feedback into its dynamics). The damped edges fade out (R 6.6–7.6 and 16–17).
- **The radius mapping is an approximation:** Paczyński–Wiita puts the innermost stable orbit at 6 M whatever the spin, so the ring
  is laid over the disc by r/r_isco (R = 6 r/r_isco). Exact for a non-spinning hole; for a spinning one it keeps the structure the
  right distance from the inner edge in units of that edge, not in M.
- Stills: `--deep N` evolves it N orbits first (default 4; 14–18 s). `shots/27-deep-gas.png`: the bright quasar seen from 45 M,
  2-D flow (top) against 3-D (bottom). Finer, sharper arcs near the hole; subtle, because this disc is opaque and thick, so density
  structure barely changes its brightness.
- Only density is used: the 3-D velocities and field don't yet reach the Doppler colours or the radio polarisation.

## 3-D gas, step 17 (performance): its real cost in the app, and counting it in the frame budget
- The app's frame budget summed its own GPU time and the 2-D gas's, but not the 3-D gas's (its own queue), so with it on the app
  thought it had more headroom than it did. Now each batch's GPU time is counted in, and shown: `GPU … ms (gas …, 3-D …)`.
- Measured in the running app (bright quasar, 1788 × 1118, camera still, `BH_FPSLOG`, another project sharing the GPU):
  off: 29–30 fps, GPU 25–35 ms. On, first version: 29–30 fps, GPU 34–42 ms, the 3-D gas 1.6–21 ms a frame, far past its 4 ms.
- Cause: each batch was sized from the last batch's time per step; on a shared GPU that jumps, and one batch that ran fast sized the
  next up to 64 steps. Now the time per step is smoothed over batches and a batch can at most double. Second run: 28–30 fps, the
  3-D gas mostly 1.3–5.8 ms (one 18 ms reading, at the same moment as an 8.7 ms 2-D gas reading: contention, not the sizing).
  `--mriticks`: 3.8 ms a frame, 8.6 M a second (3.3 orbits at r = 10 a minute; slower than step 15's 14 M a second because the
  batch now grows to the budget gradually).

## 3-D gas, step 18 (feature): its orbital speeds in the disc's Doppler shift
- The 3-D map gains a second channel: the speed round the orbit, averaged through the height, over its ring's mean, less 1 (ε).
  Where the 3-D gas is laid over the disc, each emission node's shift g = 1/|u^t (p_t + Ω L)| is recomputed with the gas turning at
  Ω(1 + ε): both the Doppler term and u^t change, u^t for both rates from the same formula (`hotUt`), so its approximations cancel in
  the ratio. The map is threaded into the tracer and the shader as texture 6 (a 1 × 1 stand-in when off; read only with DEEP).
- Result: with the switch off the picture is bit-identical to before. On, against step 16's density-only version: at most 5/255,
  mean 0.0075/255 (bright quasar from 45 M). That is the physics, not a bug: the turbulent speeds are ~3% of the orbital speed
  (δv ~ 0.3 c_s, c_s = 0.1 v_K), averaging through the height cancels most of it, and what's left shifts g by ~0.1–0.2%, below a
  display step. Kept: it's right, and costs only a texture read per node when on.

## 3-D gas, step 19 (performance): a shorter wait before the turbulence
- When the stress first appears, by seed (`BH_SEED`, in c_s; α_Maxwell in r 7.5–9.5, 9.5–12, 12–15.5 at each orbit at r = 10):

  | seed | orbit 1 | orbit 2 | orbit 3 |
  |---|---|---|---|
  | 0.1% | 0, 0, 0 | 0.64, 0.11, 0 | 0.13, 0.33, 0.10 |
  | 1% | 0.0006, 0, 0 | 0.89, 0.53, 0.01 | 0.11, 0.23, 0.06 |
  | 3% | 0.006, 0, 0 | 0.78, 0.56, 0.02 | 0.15, 0.27, 0.13 |

  The onset barely moves (the inner rings, turning fastest, go first whatever the seed); 1% gets the middle band turbulent an orbit
  sooner. The app's 3-D gas now starts from 1% (still linear: ≪ c_s; the MRI still grows by itself). Tests keep 0.1%.
- And the app gives it twice its GPU budget (8 ms) until 2.5 orbits in, as the 2-D gas has 3× while it catches up; the frame
  budget counts it (step 17), so the picture's resolution dips for those seconds instead of the frame rate.
- **Not measured:** another project's Rust builds (8 compilers, ~100% CPU) and its GPU program were running; `--mriticks` at 8 ms
  read 3.1 M a second at 2 steps a batch, against 8.6 M a second at 4 ms before, and the build took 139 s against ~12. Expected
  ~2× the warm-up rate (so ~25 s of viewing rather than ~50); to be measured on an idle machine.

## 3-D gas, step 20 (feature): its field in the radio view's polarisation, checked against the EHT
- A second 3-D map: the field averaged through the height, (B_r, B_φ, B_z) over the ring's rms |B|. In the hot flow, over the same
  radii as the density (R = 6 R_cyl/r_isco, faded at the edges), it replaces the field's direction (all three components: the MRI's
  tangling, and its own vertical share in place of the fixed VERT) and the strength factor. Caveat: the 3-D ring is a thin disc
  (h = 0.1) and the radio flow is thick; its field is taken as the same at every height, as the 2-D one already was.
- New `--polstats` (stills, radio view): net |m| = |ΣQ + iΣU|/ΣI and ⟨|m|⟩ = Σ|P|/ΣI, also after a 20 µas Gaussian blur, as EHT
  Collaboration 2021 (Paper VII) define them. M87* preset, 230 GHz, 400 × 400, ticks on:

  | field | net |m| | ⟨|m|⟩ per pixel | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|
  | 2-D gas | 0.3% | 23.0% | 2.8% |
  | 3-D gas | 0.9% | 29.3% | 7.8% |
  | EHT 2017 M87* | 1–3.7% | — | 5.7–10.7% |

  The 3-D field puts the resolved polarisation inside the measured range, and the net just below it (from well below). Not tuned:
  n_e0 and R_high are still the flux fit from before; the flux with the 3-D field wasn't rechecked. One source, one snapshot.
- `shots/28-pol-2d-3d.png`: ticks with the 2-D field (left) and the 3-D field (right).

## 3-D gas, step 21 (performance): the app's ring at 16 heights, not 32
- The machine was loaded (another project's GPU program and Rust builds), so measured in work, which load doesn't change:
  8 turbulent orbits, β = 80, orbits 3–8:

  | heights | α (3 bands) | Maxwell/Reynolds | α_mag | steps | cells × steps |
  |---|---|---|---|---|---|
  | 32 | 0.31, 0.34, 0.21 | 1.4, 1.5, 1.6 | 0.63–0.77 | 38,444 | 1 |
  | 16 | 0.23, 0.30, 0.17 | 1.3, 1.7, 1.3 | 0.62–0.75 | 17,155 | 0.22 |

  The vertical cell sets the step, so half the heights is ~4.5× less work. The stresses fall 10–28% (MRI stress converging slowly
  with resolution, as published studies find); their ratios don't move. The app's opt-in 3-D gas now uses 16 (`BH_DEEPNZ` to
  change it); the tests keep 32. Its 4-orbit warm-up for a still: 25 s against 84–150 s at 32, under the same load.
- `--polstats`, M87*, the 3-D field at 16 heights: net |m| 1.6% (EHT 1–3.7%), ⟨|m|⟩ at 20 µas 11.3% (EHT 5.7–10.7%); at 32
  (step 20) 0.9% and 7.8%. Both are single snapshots of turbulence; their scatter from moment to moment isn't measured yet, so the
  difference may be mostly that.

## 3-D gas, step 22 (feature): the polarisation's scatter over time
- One 3-D run (16 heights, seed 1%), M87* rendered at 230 GHz with its field at five moments (`--deep N`, N orbits at r = 10):

  | orbit | net |m| | ⟨|m|⟩ per pixel | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|
  | 4 | 1.6% | 36.7% | 11.3% |
  | 5 | 1.8% | 32.0% | 9.9% |
  | 6 | 1.4% | 27.2% | 7.4% |
  | 7 | 1.9% | 29.8% | 8.7% |
  | 8 | 1.6% | 28.1% | 7.5% |
  | mean ± sd | 1.7 ± 0.2% | 30.8 ± 3.8% | 9.0 ± 1.6% |
  | EHT 2017 M87* (Paper VII) | 1–3.7% | — | 5.7–10.7% |

  The net polarisation is inside the measured range at every moment, the resolved one at 4 of 5 (the first, still settling, just
  above). With the 2-D field (step 20): 0.3% and 2.8%, both well below. So the step 20–21 difference was scatter, and the result
  holds over time: the 3-D MRI field's tangling depolarises the image by about as much as M87*'s is, with nothing tuned to it.
- Caveats as before: the 3-D ring is a thin disc laid over the thick flow; Faraday rotation is included (iteration 23); the flux
  fit (n_e0, R_high) is from before the 3-D field.

## 3-D gas, step 23 (check): M87*'s flux with the 3-D field
- `--flux`, M87* at 230 GHz, 400 × 400: 2-D field 0.51 Jy; 3-D field at orbits 5, 6, 7: 0.512 Jy each (EHT: ~0.5 Jy). The peak
  brightness temperature is the same too (23.3×10⁹ K). The field's strength does enter the emission (B ∝ bScale), so the likeliest
  reading is that where the 3-D field applies (R_cyl ≈ 2.6–6.6 M for spin 0.94) the flow is optically thick at 230 GHz: there the
  brightness is the electron temperature, whatever B is. Not isolated, but either way the flux fit (n_e0, R_high) stands with the
  3-D field, and step 22's polarisation comes with the right total flux.

## 3-D gas, step 24 (feature): vertical gravity, and the stress ratio comes right
- `BH_STRAT`: vertical gravity −Ω²z (for Paczyński–Wiita the vertical frequency equals the orbital one), the isothermal Gaussian
  ρ = exp(−z²/2H²), H = c_s/Ω(r), as the equilibrium the radial ghosts and damping zones hold to, ±2H high, periodic in z (the
  stratified setup of Davis, Stone & Pessah 2010). 96 × 64 × 64 (16 heights per H).
- Quiet check (no field, no seed, 1 orbit): stresses 0, the Gaussian holds.
- 8 orbits, net vertical field β = 80 at the midplane, orbits 3–8:

  | | Maxwell/Reynolds (r 7.5–9.5, 9.5–12, 12–15.5) | α_mag | α |
  |---|---|---|---|
  | unstratified (steps 8–14) | 1.0–2.0 | 0.57–0.80 | 0.2–0.4 |
  | stratified | 4.4, 4.3, 4.6 | 0.43, 0.42, 0.44 | 0.21, 0.25, 0.12 |
  | published | ~3–5 (Hawley et al. 1995; Davis et al. 2010; arXiv:2105.01091) | ~0.4 (Hawley et al. 2011) | |

  Both now match. Steps 8–14 ruled out resolution, the inner edge, the solver and the wedge; it was the unstratified slab, as step 14
  concluded: without vertical gravity the net field drives channel flows whose radial streams carry an outsized Reynolds stress.
- Caveats: α includes the channel burst at orbits 2–3 (α > 1) and then falls (0.3 at orbit 4 to ~0.08 at 8); with periodic z
  and net flux, longer runs are needed for a steady state. β is low throughout (≈ 2.3 at |z| < H, 1.5 at |z| > 1.5H): the
  corona more magnetised than the midplane, as stratified simulations find (Miller & Stone 2000), but the midplane more strongly
  magnetised than typical zero-net-flux runs (β ~ 10–100). The app's 3-D gas is still unstratified; next: whether to switch it.

## 3-D gas, step 25 (performance + a correction): the app's 3-D gas stratified; step 22's EHT match doesn't hold up
- Stratified at 8 heights per H (96 × 64 × 32 over ±2H), 8 orbits: Maxwell/Reynolds 3.1, 3.2, 4.9, α_mag 0.37–0.52 (16 per H,
  step 24: 4.3–4.6, 0.42–0.44; published ~3–5, ~0.4); α 0.11–0.17 (lower, the usual resolution dependence). Same work as the
  original 32-height slab, ~2.25× step 21's 16-height slab: at a fixed 4 ms a frame the gas evolves ~2.25× more slowly. The app's
  3-D gas is now this (Gaussian start, 1% seed); `BH_DEEPFLAT` gives step 21's slab. Its velocity through the height is now
  density-weighted (the thin layers above count for their mass).
- **The correction.** A stratified disc's toroidal field reverses across the midplane, so averaged through the whole height it
  mostly cancels: M87* then gave net 0.1–0.3%, ⟨|m|⟩₂₀ 1.3–1.4%. The sounder reduction gives the flow above the midplane the field
  of the disc's upper half and below it the lower's (the field map now holds both). With that, M87* at orbits 5–7:

  | 3-D gas | net |m| | ⟨|m|⟩ at 20 µas |
  |---|---|---|
  | stratified, by hemisphere (now the default) | 0.1–0.3% | 0.7–1.9% |
  | slab, by hemisphere | 0.3–0.5% | 2.2% |
  | slab, whole height (step 22) | 1.7 ± 0.2% | 9.0 ± 1.6% |
  | EHT 2017 M87* | 1–3.7% | 5.7–10.7% |

  So step 22's match came from one choice of how to lay a thin disc's field over a thick flow; an equally defensible choice gives
  values 4–5× lower. **The match is not robust and shouldn't be claimed.** The weak link is that mapping: the right test needs a
  3-D simulation of the thick radio-emitting flow itself (a torus in the hot-flow regime), not a thin ring. Flux unchanged (0.506 Jy).

## 3-D gas, step 26 (feature): the full gravity, and a first thick flow (not usable yet)
- Stratified runs now use the full Paczyński–Wiita pull, −R̂/(R − 2)² with R = √(r² + z²), not the thin −Ω²z. With rotation on
  cylinders at the midplane rate, the isothermal ρ = exp(−(Φ(R) − Φ(r))/c_s²), Φ = −1/(R − 2), is an exact equilibrium at every
  height, thin or thick (radially, c_s² ∂ln ρ/∂r = −∂Φ/∂r(r, z) + Ω²r); for z ≪ r it is step 24's Gaussian. `BH_THICK=h` sets
  H/r = h at r = 10 (stratified, ±2H). Quiet check (no field, no seed), h = 0.3: nothing moves in an orbit.
- Thin (h = 0.1) rerun with the full gravity, 8/H: Maxwell/Reynolds 7.3, 6.0, 12.0, α_mag 0.32–0.61, against step 25's 3.1–4.9
  for terms that changed by ~h² ≈ 1%. **So the run-to-run scatter over 8 orbits is large**, and steps 24–25's ratios are single
  draws, not measurements: longer runs and time averages are needed before quoting them.
- Thick, h = 0.3, β = 80, 96 × 64 × 64: the MRI grows (α_Maxwell to 0.42 at orbit 3) and then decays (0.008–0.01 by orbit 8),
  with almost no Reynolds stress (Maxwell/Reynolds 13–18). Not sustained turbulence: not yet usable for the radio view. Suspects:
  the net flux leaving through the periodic vertical boundary's gravity jump, and too few cells across the thick flow's larger
  structures. Left there.

## 3-D gas, step 27 (measurement): the stratified ring's sustained state, over 30 orbits
- Stratified, h = 0.1, 96 × 64 × 32 (8/H), full gravity, β = 80, 30 orbits, two seeds (0.1% and 0.3% of c_s). Per-orbit stresses
  block-averaged (α_Maxwell and Maxwell/Reynolds in r 7.5–9.5, 9.5–12, 12–15.5):

  | seed | orbits 5–12 | 12–20 | 20–30 | 5–30 |
  |---|---|---|---|---|
  | 0.1% | 0.036 0.028 0.021 · 3.2 2.0 1.7 | 0.012 0.007 0.008 · 2.5 0.6 1.2 | 0.013 0.018 0.011 · 3.6 2.0 2.2 | 0.019 0.017 0.013 · 3.1 1.5 1.7 |
  | 0.3% | 0.032 0.029 0.021 · 2.1 1.3 1.1 | 0.018 0.030 0.027 · 2.2 1.6 2.6 | 0.047 0.061 0.020 · 3.3 2.3 2.8 | 0.033 0.042 0.023 · 2.7 1.8 2.0 |

  Averaged from orbit 5 (the code's own sums): α 0.020–0.066, α_mag 0.18–0.32, Maxwell/Reynolds 1.7–3.4.
- **Correction to steps 24–25:** their 4.3–4.6 and 0.42–0.44 came from 8-orbit runs averaged from orbit 3, so mostly the channel
  burst. In the sustained state the ratio is ~1.5–3 (published ~3–5) and α_mag ~0.2–0.3 (~0.4): stratification brings them
  closer than the slab's 1.0–2.0 and 0.6–0.8, but doesn't match. Block averages within a run vary by ~2×, so anything from one
  short run is a draw. Remaining suspects: resolution (8/H; published runs use 25–100/H) and the periodic vertical boundary.

## 3-D gas, step 28 (measurement): vertical resolution
- As step 27 (stratified, 30 orbits, seed 0.1%) at 96 × 64 × 64 (16 heights per H, not 8):

  | | orbits 5–12 | 12–20 | 20–30 | 5–30 |
  |---|---|---|---|---|
  | α_Maxwell · Maxwell/Reynolds | 0.035 0.046 0.054 · 1.8 1.5 2.2 | 0.009 0.007 0.017 · 1.0 0.6 1.4 | 0.030 0.035 0.022 · 2.6 2.4 3.3 | 0.025 0.029 0.029 · 1.9 1.6 2.2 |

  From orbit 5: α 0.041–0.056, α_mag 0.28–0.36 (8/H: 0.18–0.32), Maxwell/Reynolds 1.6–2.8 (8/H: 1.7–3.4). 535 s (shared GPU).
- So vertical resolution nudges α_mag towards ~0.4 but doesn't move the ratio. The coarsest direction is round the orbit:
  r Δφ ≈ 0.25 M at r = 10, ~4 cells per H (radially 8, vertically 8–16). Next: the same with twice the cells round the orbit.

## 3-D gas, step 29 (measurement): resolution round the orbit, and the Reynolds stress's definition; conclusion
- As steps 27–28 at 96 × 128 × 32 (twice the cells round the orbit: ~8 per H): from orbit 5, Maxwell/Reynolds 2.2, 1.7, 1.7
  (block averages 1.0–4.2), α_mag 0.23–0.32, α 0.035–0.057. Unchanged.
- The Reynolds stress with both means taken out, ⟨ρ δv_r δv_φ⟩, against ⟨ρ v_r δv_φ⟩ (8/H, 30 orbits): identical to the
  digit (3.4, 1.7, 1.9). The mean radial flow doesn't inflate it.
- **Conclusion.** The stratified ring's sustained Maxwell/Reynolds is ~2 (1.5–3 by band, seed and block), unmoved by doubling
  the cells in any direction, by the solver (step 12), the wedge (14) or the definition. That is the range global simulations
  with a net vertical field report (~3:1 and ~2:1, arXiv:1309.6916), not the ~4–5 of shearing boxes, which this isn't. α_mag
  0.2–0.36 against ~0.4: a little low. Taken as this setup's answer; the investigation is closed.

## 3-D gas, step 30 (feature): why the thick flow died, and a thick flow that lives
- `--mridiscturb` now prints, each orbit, the gas mass in r 9.5–12 (over its start), β there, and the mean B_z (over the start's).
- **Cause.** With the start's net vertical field at β = 80, the first channel burst (α up to 0.6–0.7) blows ~80% of the gas
  out of the band and carries off the net flux (⟨B_z⟩ 1 → ~0), thin or thick: h = 0.1 keeps 18% of its mass, h = 0.2 23%. The
  thin ring then sustains zero-net-flux turbulence (steps 27–29's α ~0.02–0.06); thicker flows (h = 0.15, 0.2, 0.3) don't, and
  decay to α ~0.005. β = 80 net flux is far stronger than published stratified runs (Bai & Stone 2013, ApJ 767, 30:
  β₀ = 10³–10⁵); it is close to a magnetically arrested state.
- **A thick flow that lives:** h = 0.2, 96 × 64 × 64 (16 heights per H), 12 orbits:

  | β at start | burst (peak α_Maxwell) | mass left at 12 orbits | ⟨B_z⟩ | α from orbit 5 | Maxwell/Reynolds | α_mag |
  |---|---|---|---|---|---|---|
  | 400 | 0.23 | 0.27 | −0.2 | dies to ~0.008 | 2.2–3.4 | 0.37–0.38 |
  | 1600 | 0.04 | 0.55 | 0.04–0.8 | 0.017–0.030, sustained | 4.0–6.4 | 0.32–0.40 |

  At β = 1600 the turbulence holds through 12 orbits with α_mag ≈ 0.4. Caveat: the band still loses ~45% of its gas in 12
  orbits, faster than viscous spreading at α 0.03 (~130 orbits); likely radial exchange with the damping zones. Not yet tried
  longer. The app's thin ring still starts at β = 80 (its maps are relative to each radius's mean, so its mass loss doesn't
  show, but its first orbits are the burst).

## 3-D gas, step 31: the app's ring starts at β = 400
- At the app's grid (96 × 64 × 32, stratified, h = 0.1), 16 orbits, r 9.5–12:

  | β at start | burst (peak α_Maxwell) | ⟨B_z⟩ after | mass at 16 orbits | α from orbit 5 | Maxwell/Reynolds | α_mag |
  |---|---|---|---|---|---|---|
  | 80 (before) | 0.65 | ~0 | 0.26 | 0.028–0.044 | 1.7–3.8 | 0.23–0.27 |
  | 400 (now) | 0.12 | 0.2–0.3 | 0.27 | 0.037–0.061 | 2.6–4.4 | 0.27–0.36 |

  β = 400 has no violent opening burst, keeps a quarter of its net flux, and comes closer to the published ratios. Weaker
  can't be resolved here: at β = 1600 the fastest MRI wavelength, 2π v_A/Ω ≈ 0.22 H, is under 2 cells at 8 per H. The
  MRI peaks an orbit later, so the app's double-budget warm-up runs 3.5 orbits, not 2.5. Render: `shots/29-deep-beta400.png`.
- The gradual mass loss (to ~0.27 by 16 orbits) is the same either way; it is the open question from step 30.

## 3-D gas, step 32 (measurement): where the ring's gas goes
- `BH_MASSPROF` prints the mass by radius (bins 6–7 | 7–7.5 | 7.5–9.5 | 9.5–12 | 12–15.5 | 15.5–17 | 17–18, each over its start)
  every 4 orbits, and the whole ring's. App setup (stratified, β = 400, 96 × 64 × 32):

  | orbits | flat profile (default): bins · total | steady profile (`BH_STEADY`): bins · total |
  |---|---|---|
  | 4 | — · 0.81 | 0.95 0.69 0.42 0.41 0.52 0.55 0.80 · 0.55 |
  | 8 | 1.05 0.92 0.88 0.51 0.41 0.67 0.95 · 0.62 | 0.89 0.65 0.39 0.27 0.40 0.64 0.89 · 0.48 |
  | 12 | 0.99 0.90 0.73 0.37 0.41 0.71 0.94 · 0.59 | 0.91 0.72 0.39 0.26 0.33 0.61 0.87 · 0.46 |
  | 16 | 1.05 1.00 0.66 0.27 0.41 0.75 0.96 · 0.58 | 0.91 0.75 0.43 0.26 0.32 0.66 0.93 · 0.48 |

- **Answer.** The ring loses 40–50% of its gas once, while the MRI grows and its first channel flows (laminar radial streams)
  carry gas into the edges' damping zones, which absorb it; after orbit ~8 the total holds (0.58–0.62, 0.46–0.48). Not an
  ongoing drain, and not the initial profile's viscous evolution: starting from the steady accretion disc instead (νΣ
  constant, Σ ∝ r^−3/2, midplane ρ ∝ r^−3, rotation reduced by its pressure gradient, B_z ∝ r^−3/2 for constant β; Shakura &
  Sunyaev 1973) loses as much, sooner. That profile stays as an option (`BH_STEADY`, exact at rest: stresses 0 over an orbit),
  not the default. Steady-state stresses with it: α 0.02–0.05, Maxwell/Reynolds 3.2–4.8, α_mag 0.19–0.32.
- The app's maps are relative to each radius's mean, so the one-off loss doesn't show. Step 30's thick β = 1600 run was still in
  its slower growth phase at 12 orbits, which is why its band was still losing gas.

## 3-D gas, step 33 (performance): the app's 3-D gas takes half the steps
- `--mriticks` now runs the app's own ring (`forApp`, past 4 orbits of growth) and reports what sets the step. The stratified ring
  took steps of 0.04 M against the slab's 0.12 M (4 orbits a minute against 23 at a 4 ms budget, at twice the cells). The fastest
  cells sit in the thin corona over the inner edge (r ≈ 6.2, 3.5 local H up, ρ ≈ 0.004): Alfvén speed ~3 c_s plus inflow ~2 c_s.
- The app's Alfvén-speed ceiling is now 3 c_s, not 10 (`BH_VAMAX` overrides; the measurement tool keeps 10). Over the same 16
  orbits (β = 400, 96 × 64 × 32): 35,531 steps against 69,016. Stresses within run-to-run scatter: α 0.039–0.048 (0.037–0.071),
  Maxwell/Reynolds 3.0–4.4 (2.4–3.8), α_mag 0.27–0.37 (0.24–0.35). Cost: the ceiling adds gas to the corona (r 9.5–12 keeps
  0.49 of its gas, not 0.24; β 11 at the midplane, 3.4 above 1.5H, against 6.6 and 2.2). The app shows density relative to each
  radius's mean. Wall-clock not measured cleanly: another program had the CPU and GPU loaded throughout.

## Fix: M87* and Sgr A* in visible light
- Reported: M87* with the radio view off showed a dim red crescent. Choosing a preset turns the gas supply off (so the measured,
  flux-fitted density and brightness are kept), and with it off the accretion state wasn't worked out: the visible view drew a
  cold thin disc reaching the ISCO at ~10⁻¹⁰ of Eddington, which can't exist there.
- The hot-flow presets now keep their measured feeding (`fed`: M87* 10⁻⁵, Sgr A* 10⁻⁸ Eddington, with the mass and brightness
  they were set with; changing either drops it). While the supply is off it sets the flow's state, as a supply would: far below
  ṁ_crit ≈ 0.027 there is no thin disc near the hole (Narayan & Yi 1995), so the visible view shows the shadow against lensed
  stars (`shots/30-m87-visible.png`). The radio view is unchanged (M87* 0.51 Jy). Only those two: Cyg X-1's assumed 2% sits just
  under ṁ_crit, and whether its disc is truncated is disputed, so it keeps its disc. `--visible` renders a preset with the radio
  view off.

## 3-D gas, step 34 (feature): the radio view's field from a thick 3-D flow; Faraday rotation decides M87*'s polarisation
- With the 3-D gas and the radio view both on, the app now runs step 30's thick flow (H/r = 0.2 at r = 10, β = 1600 at the start,
  96 × 64 × 64, 16 cells per H) and the radio view takes its field from that (by hemisphere, as step 25), not from the thin ring.
  Switching between the views makes the other ring afresh; the thick one gets the double warm-up budget for 8 orbits (its MRI peaks
  at 5–9). Stills: `--deep N` takes the thick ring when the preset or look is in the radio view. 12 orbits: 48 s.
- **Correction to step 33:** its Alfvén-speed ceiling of 3 never reached the app (the edit's anchor didn't match, unnoticed). Now
  in `forApp` for both rings; the thin ring's step goes from 0.04 M to 0.07 M.
- M87* at 230 GHz after 12 orbits of the thick flow (preset: β = 10, R_high = 160, n_e0 fitted to 0.5 Jy):

  | | flux | net |m| | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|
  | thick flow, as the preset is | 0.506 Jy | 0.2% | 0.6% |
  | the same, Faraday rotation off (`BH_NOFARADAY`, test only) | — | 1.4% | 9.3% |
  | thin-ring 2-D field, no 3-D gas | — | 0.3% | 2.8% |
  | EHT 2017 | 0.5 Jy | 1–3.7% | 5.7–10.7% |

  The thick flow's field itself gives polarisation inside the EHT range; internal Faraday rotation scrambles it to under 1%. That
  is what EHT 2021 Paper VIII found for weakly magnetised (SANE-like) models with cold electrons; strongly magnetised (MAD) models
  pass. Here, with R_high = 20 and n_e0 refitted towards 0.5 Jy:

  | β (hot flow) | n_e0 | flux | net |m| | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|---|
  | 10 | 3×10⁵ | 0.90 Jy | 0.2% | 0.8% |
  | 3 | 3×10⁴ | 0.28 Jy | 1.1% | 15.9% |
  | 1 | 5×10³ | 0.14 Jy | 1.2% | 16.2% |

  Weak field: Faraday-depolarised below the EHT range; strong field: above it; the EHT's values lie between β = 3 and 10. The same
  ordering as Paper VIII's, from this model. Not fitted further, and the preset is unchanged (a refit of β, R_high and n_e0 together
  would also have to keep the ring's size and flux).

## 3-D gas, step 35 (performance, measurement): the thick ring's cost
- `BH_THICKTICK=1 --mriticks` times the radio view's thick ring. At a 4 ms budget (Alfvén ceiling 3 c_s):

  | ring | cells | GPU a step | M a step | orbits at r = 10 a minute |
  |---|---|---|---|---|
  | thin (thin-disc view) | 196,608 | 1.3 ms | 0.07 | 3.5 |
  | thick (radio view) | 393,216 | 2.6 ms | 0.06 | 1.6 |

  Both are limited by the corona over the inner edge (r ≈ 6.1, 5 local H up, ρ ~10⁻⁴, v_A at the 3 c_s ceiling). The thick ring's
  8-orbit warm-up takes ~3 minutes in the app at the doubled budget. Machine shared with another heavy GPU program throughout.
- Open: a report of straight-edged patches in the live radio view, zoomed in at 3° field of view. Not reproduced in stills (3-D gas
  on or off, wide or 3° view); the samplers are linear, and the radio view retraces whole every frame, so not banding.

## 3-D gas, step 36 (feature): M87* fitted to the EHT's flux and polarisation with the thick 3-D flow
- Between step 34's bracket (β 3 too polarised, β 10 Faraday-depolarised), with R_high = 20 and n_e0 refitted to 0.5 Jy:

  | β | n_e0 | flux | net |m| | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|---|
  | 6 | 1.5×10⁵ | 0.82 Jy | 0.9% | 2.5% |
  | 5 | 9×10⁴ | 0.51 Jy | 0.4% | 4.3% |
  | 4 | 6×10⁴ | 0.46 Jy | 0.5% | 9.7% |
  | 4 | 7×10⁴ | 0.64 Jy | 0.3% | 7.9% |

- **Fit: β = 4, R_high = 20, n_e0 = 6.3×10⁴**, the thick flow at three moments:

  | orbit | flux | net |m| | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|
  | 10 | 0.511 Jy | 1.4% | 10.3% |
  | 12 | 0.511 Jy | 0.4% | 9.2% |
  | 14 | 0.511 Jy | 0.8% | 9.7% |
  | EHT 2017 (Paper VII) | 0.5 Jy | 1–3.7% | 5.7–10.7% |

  ⟨|m|⟩ sits inside the EHT range at all three; net |m| reaches its low end at one of three. The ring keeps its size
  (`shots/32-m87-thick-fit-pol.png`). As in EHT 2021 Paper VIII, a fairly strongly magnetised flow with hotter electrons passes
  where the weakly magnetised, cold-electron one is Faraday-depolarised. Holds only with the 3-D gas's field; the preset (β 10,
  R_high 160, n_e0 2.4×10⁶) is unchanged, as it serves the radio view without the 3-D gas too. To see it:
  `--preset "M87*" --rhigh 20 --ne0 6.3e4 --deep 12` with β = 4 and polarisation on in the look. Not yet checked: the polarisation
  pattern's handedness (the EHT's β₂ phase) and the ring's measured diameter.

## 3-D gas, step 37 (performance): a tighter Alfvén ceiling in the damping zones only
- The fastest cells for both rings sat in the inner damping zone's corona (r ≈ 6.1), which only absorbs. The ceiling now tightens
  from 3 c_s to c_s across the zones, with their damping weight R; the ring between them is untouched.
- Steps: thin 0.07 → 0.08 M; thick 0.06 → 0.06 M. The fastest cells are now set by sound speed plus inflow at the inner edge
  (thin: r 6.7, |v| 2.8 c_s; thick: r 6.1, |v| 1.5 c_s, v_A 1.4 c_s), where orbits are quickest: little left to gain there
  without moving the inner edge out. A small win; kept since it changes nothing outside the zones.

## 3-D gas, step 38 (feature): β₂, the polarisation pattern, for step 36's M87* fit
- `--polstats` now also gives β₂ (Palumbo, Wong & Prather 2020): Σ P e^{−2iφ} / Σ I within 40 µas, from the 20 µas image. Its
  phase is unchanged by rotating the picture and flips sign in a mirror; 0° is a radial EVPA pattern, ±180° an azimuthal one.
  Tick angle χ and position φ are both anticlockwise from the screen's x axis; on the sky both are from north through east, and
  the 90° shifts cancel. The M87* preset looks from above the spin axis, so its flow turns anticlockwise on screen: the mirror of
  M87* (clockwise on the sky), and EHT 2021 Paper VIII's −163° to −129° maps to +129° to +163° here.
- The fit (β 4, R_high 20, n_e0 6.3×10⁴, thick 3-D flow):

  | orbit | |β₂| | arg β₂ |
  |---|---|---|
  | 10 | 0.063 | +33° |
  | 12 | 0.071 | +59° |
  | 14 | 0.068 | +17° |
  | EHT 2017 (mirrored) | 0.04–0.07 | +129° to +163° |

  **The amplitude matches; the phase doesn't, by ~100°.** The pattern is mostly radial EVPAs, as synchrotron gives from a field
  wound round the hole; the thick flow's field is toroidal (B_φ/B_r ~3–4, step 29). The EHT's near-azimuthal pattern needs strong
  poloidal (vertical) field threading the flow, as in magnetically arrested discs, which Paper VIII favours on exactly this
  measure. This model has no such flux: a periodic wedge's net vertical field (β = 1600 at the start) is weak. So step 36's fit
  matches flux and fractional polarisation but not the pattern. Next for this: a MAD-like start (strong net vertical flux).

## 3-D gas, step 39 (feature test): stronger vertical flux doesn't turn β₂ the EHT's way
- `BH_THICKBETA` sets the thick ring's starting β (1600 by default). With step 36's fit, after 12 orbits:

  | thick ring's β at the start | flux | ⟨|m|⟩ at 20 µas | net |m| | |β₂| | arg β₂ |
  |---|---|---|---|---|---|
  | 1600 (step 38) | 0.511 Jy | 9.2% | 0.4% | 0.071 | +59° |
  | 100 | 0.511 Jy | 10.7% | 0.7% | 0.075 | +10° |
  | 25 | 0.511 Jy | 8.7% | 1.0% | 0.057 | −7° |
  | EHT 2017 (mirrored) | 0.5 Jy | 5.7–10.7% | 1–3.7% | 0.04–0.07 | +129° to +163° |

- Rotation sense checked: a thin disc seen nearly edge-on from above is brighter on the screen's left (Doppler: the near side
  approaching), so the flow turns anticlockwise on screen from above, and the mirrored target stands.
- More net vertical flux moves the phase away from the EHT's (+40° → −7°), not towards it. In a periodic wedge, a strong start
  doesn't make a magnetically arrested flow: the flux can't pile up at the hole, and the first channel burst wrecks it (step 30).
  So β₂'s phase isn't fixed by the start's strength. Open questions: the field's handedness as the radio view lays it on (the sign
  of B_r B_φ relative to the orbit, which sets the spiral's twist), and the radio view's own analytic field still mixed in.

## 3-D gas, step 40 (feature check): β₂'s conventions verified; the EHT pattern needs vertical field
- The radio view's own analytic field, no 3-D gas, Faraday rotation off (`BH_NOFARADAY`), M87* preset, after the published
  expectations for a face-on ring (Palumbo, Wong & Prather 2020; Narayan et al. 2021: toroidal → radial EVPAs, arg β₂ ≈ 0°;
  radial → azimuthal EVPAs, ≈ ±180°; the two spiral senses opposite signs):

  | field | |β₂| | arg β₂ |
  |---|---|---|
  | toroidal (pitch 0°) | 0.35 | −12° |
  | radial (pitch 90°) | 0.37 | +168° |
  | trailing spiral (+45°) | 0.28 | +90° |
  | leading spiral (−45°) | 0.25 | −115° |
  | toroidal + strong vertical (vertical share 3) | 0.07 | **+132°** |
  | EHT 2017 (mirrored) | 0.04–0.07 | +129° to +163° |

- So the measure is right, and the 3-D gas's +17° to +59° (steps 38–39) is its field being mostly toroidal. A dominant vertical
  field lands in the EHT's range, with its |β₂| too: the argument EHT 2021 Paper VIII makes for M87* being magnetically arrested.
- The periodic 3-D ring can't make that: its net vertical flux is fixed by the start (periodic in z), and the MRI's toroidal
  field always outgrows it. Arrested flux has to come from the flux carried in with the gas (item 1's φ, the same input that sets
  the jet), not from the ring. Next for this: tie the radio view's vertical share to φ/φ_MAD, if a published relation for the
  field's mix near the hole in arrested flows can be found (Tchekhovskoy et al. 2011; Narayan et al. 2022).

## 3-D gas, step 41 (performance): the radio view skips the edge-finding where the edge is thin
- Profiled the radio view (M87*, 1788×1118): trace ~63 ms a frame (84 ms with the GPU shared). Without hot(), 0.3 ms: the flow's
  emission is all of it. `BH_HOTCOUNT` counts per ray: 69.5 steps, 48 hot() calls, plus 1.09 entries from empty space (the jet
  funnel) at 13 more calls each (6 to bisect for the edge, 7 across the layer): ~22% of the calls.
- Those 13 exist for opaque edges, where a straight step from 0 misplaced the surface (the jets' sawtooth). Where the entering
  step is thin (Δτ < 0.02), where the edge falls inside it can't show: now one step there, α linear from 0 (∫ S α dλ = S Δτ).
- Result: trace 63 → 45–51 ms. Without ticks the image is pixel-identical; flux 0.509 → 0.511 Jy, ⟨|m|⟩ 23.0 → 23.3% per pixel,
  2.8% at 20 µas either way, β₂ +49° → +48°. With ticks on, 1.6% of pixels differ: ticks crossing their on/off threshold.
  Opaque entries (Δτ ≥ 0.02, the jets) keep the full path. `BH_NOHOT` (emission off, timing only) kept as a tool.

## 3-D gas, step 42 (feature, not done): no published φ → field-geometry relation
- Wanted: the radio view's vertical share set by the flux the gas brings (φ/φ_MAD, item 1), so M87*'s β₂ phase follows from the
  same input as its jet. Searched the GRMHD/EHT literature: only qualitative statements, no relation to code:
  - SANE flows are toroidal-dominated at large radii, with toroidal and poloidal comparable near the photon orbit (polarised
    radiative-transfer studies of Sgr A*, e.g. arXiv:1601.05550);
  - in MADs, magnetic pressure dominates near the horizon, and at low spin the radial field exceeds the toroidal (attributed to
    Chatterjee & Narayan 2022; arXiv:1206.1213 cites it);
  - Narayan et al. (2021)'s ring models fit M87*'s EVPA pattern with a field geometry, but per source, not as a function of φ.
- Not invented: the vertical share stays a radio-view setting (`vert`), as before. Step 40's table shows what setting it does.

## 3-D gas, step 43 (performance, no gain): where the radio view's 45 ms goes
- Step 41's "0.3 ms without hot()" was dead code: with nothing using the loop, the compiler removed it. Kept live (`BH_NOHOT`
  now writes the ray's end state), the geodesics alone take 11–14 ms; hot() without polarisation ~26 ms more; polarisation ~6 ms
  (M87*, 1788×1118: trace 39–40 ms without polarisation, 45–48 ms with).
- The emission's outer radius (`BH_HOTRMAX`, 60 M) can come in: at 40 M, M87* is unchanged and Sgr A*'s flux drops 0.4%
  (2.48 → 2.47 Jy), at 20 M 6%. But the trace isn't faster (40–43 ms either way): calls past the radius return at once, and
  the cost is the full calls inside ~20 M, where the steps are short. Left at 60 M.
- What's left to try: fewer full calls inside (a step limit set by the flow's own gradients rather than 0.1 r), or caching the
  per-position quantities (density, temperature, field) that don't depend on the ray in a 3-D texture each frame.

## 3-D gas, step 44 (feature): the radio view's lumps come from the simulated flow
- With the 3-D gas on, the radio view's clumps were still the noise texture's (log-normal, HTURB); only the field came from the
  3-D flow. Now, over the 3-D ring's radii (the same fade-in weight as the field), the clump factor is the thick flow's own
  column density over its ring's mean, as the visible view's deepFactor already does for the thin disc.
- M87* (step 36's fit, thick flow after 12 orbits): the grainy noise gives way to the flow's own large lopsided arcs and streaks
  (`shots/33-radio-sim-density.png`, noise left, simulated right).
- The noise's lumps averaged above 1 (a log-normal's mean is e^{σ²/2} its median), so the flux fell 0.51 → 0.385 Jy; refitted
  n_e0 6.3×10⁴ → 7.2×10⁴: 0.514 Jy, ⟨|m|⟩ 7.7% at 20 µas (EHT 5.7–10.7%), net 0.9% (EHT 1–3.7%), |β₂| 0.064 (EHT 0.04–0.07),
  arg β₂ +59° (step 40: the toroidal field's; the EHT needs vertical). All but the phase in or at the EHT's ranges.

## 3-D gas, step 45 (performance, not taken): the radio view's step inside 62 M
- `BH_HOTSTEP` sets the step cap inside 62 M (fraction of r; 0.1 by default; the optical-depth cap stays). Time at 1788×1118
  (M87*): 0.1 → 33 ms, 0.15 → 28 ms, 0.2 → 19 ms. But the flux converges only first-order:

  | step | 0.2 r | 0.15 r | 0.1 r | 0.05 r | 0.025 r |
  |---|---|---|---|---|---|
  | M87* | 0.475 Jy | 0.491 | 0.509 | 0.529 | 0.537 |
  | Sgr A* | 2.34 Jy | 2.40 | 2.48 | 2.53 | 2.58 |

  and per-pixel structure keeps changing even between 0.05 r and 0.025 r (Sgr A*: mean |Δ| 5/255): the clumps' noise and
  the flow's turbulence vary on scales the steps undersample, so the sum along the ray converges slowly.
- Kept at 0.1 r: ~5–7% short of converged in flux. The presets' densities were fitted at this step, so their 0.5 / 2.4 Jy hold
  as fitted; the absolute n_e0 they quote is biased high by about that much. Larger steps would trade accuracy for speed, so no.

## 3-D gas, step 46 (bug fix + correction): the 3-D field's strength was always capped at 5×
- **Bug:** in discRowMean, the store of each ring's field rms, `mean[2 n_r + i] = sqrt(b2 / …)`, sat after a `//` on the same
  line: commented out, never set. The radio view divided the 3-D field by ~10⁻¹², so its strength factor hit its 5× cap
  everywhere: B 5× too strong across the radio flow whenever the 3-D gas was on (since step 34).
- **And a modelling fix:** the field's strength was taken from the length of the half-column's *mean* vector over the ring's
  rms, a turbulent field's mean mostly cancelling, so that measured how coherent the field is, not how strong. The map now
  carries each half-column's own rms over the ring's (`.w`); strength from that, direction from the mean, as before.
- **Corrections:** step 36's M87* fit (β 4, R_high 20, n_e0 6.3×10⁴; 40× below the preset) compensated for the 5× field; it,
  and steps 37–39's and 44's numbers with the 3-D gas, are void. Step 40 (no 3-D gas) and the β₂ conventions stand.
- **Now, the presets' own settings with the thick 3-D flow after 12 orbits:**

  | | flux | ⟨|m|⟩ at 20 µas | net |m| | |β₂| | arg β₂ |
  |---|---|---|---|---|---|
  | M87* | 0.44 Jy (EHT 0.5) | 12.3% (EHT 5.7–10.7%) | 1.0% (1–3.7%) | 0.117 (0.04–0.07) | +4° (mirrored +129°…+163°) |
  | Sgr A* | 1.87 Jy (EHT 2.4) | 24.2% | 2.2% | 0.198 | +46° |

  So the 3-D gas now sits close to the measured fluxes with the presets as fitted without it (Sgr A* had been a saturated
  15 Jy column). Not refitted yet.

## 3-D gas, step 47 (feature): Sgr A*'s 230 GHz light curve from the 3-D gas
- `--lightcurve N,dt` (with `--deep`, the radio view, `--preset`): after the still, N more pictures dt ring orbits apart as the
  3-D gas keeps evolving, with the 230 GHz flux of each. Ring time → real time by the orbit at the mapped radius (R = 10 ↔
  r = 10 r_isco/6, P = 2π(r^1.5 + a)): 0.76 real M per ring M for Sgr A*. M₃ = σ/μ within 530 M windows (3 h of Sgr A*;
  Wielgus et al. 2022), averaged as in EHT 2022 Paper V.
- Sgr A* (preset, thick 3-D flow, 12 orbits then 36 pictures 0.25 orbits ≈ 30 M apart, 1088 M in all):
  mean 1.905 Jy, σ/μ 0.015 overall; **M₃ 0.009 and 0.019** in its two windows, against the 2017 light curves' 0.03–0.05.
  Published GRMHD models mostly vary too much on this measure (Paper V); this varies too little.
- Why, most likely: the map gives each radius's density over its own ring's mean, so the accretion rate's swings, the main
  source of variability in those simulations, are divided out; and the 3-D ring covers only R 6.6–17 (r 2.2–5.8 M here).
  Next for this: keep the ring's mean density's change in time (over its long-run mean) in the map.

## 3-D gas, step 48 (feature): the ring's accretion swings reach the picture
- The map's density is now each column's over its ring's *long-run* mean (an exponential average over τ = 5 orbits at R = 10,
  kept on the GPU beside the other ring means), not over the ring's mean at that moment: how much gas each ring holds, which
  swings with the inflow, now shows. Both views use it (the thin disc's deepFactor and the radio view's clumps).
- Sgr A* light curve, as step 47 (12 orbits, then 36 pictures ~30 M apart, 1088 M):

  | | mean | σ/μ overall | M₃ (530 M windows) |
  |---|---|---|---|
  | step 47 (ring's mean at the moment) | 1.905 Jy | 0.015 | 0.009, 0.019 |
  | now (long-run mean) | 1.869 Jy | 0.033 | 0.023, 0.018 |
  | Sgr A* 2017 (Wielgus et al. 2022) | 2.4 Jy | | 0.03–0.05 |

  Closer, still a little low. What's left out: the 3-D ring covers only r 2.2–5.8 M here (outside it, the noise's clumps are
  fixed in time), the field's swings in strength over the ring's long-run rms are still divided out, and no flares (the hotspot
  is a separate setting).

## 3-D gas, step 49 (feature): the field's strength swings too; Sgr A*'s M₃ in the observed range
- The radio view's field strength is now each half-column's rms over its ring's *long-run* rms (the same 5-orbit average as
  step 48's density), so the field's own growth and decay reach the emission (B enters steeply at 230 GHz).
- Sgr A* light curve, 12 orbits then 72 pictures ~30 M apart (2176 M, four 530 M windows):

  | | mean | σ/μ overall | M₃ by window |
  |---|---|---|---|
  | step 48 (density only) | 1.869 Jy | 0.033 | 0.023, 0.018 |
  | now (density and field) | 1.57 Jy | 0.164 | 0.132*, 0.044, 0.042, 0.073 |
  | Sgr A* 2017 (Wielgus et al. 2022) | 2.4 Jy | | 0.03–0.05 |

  *The first window is a start-up transient: the long-run means start from one moment at orbit 12, while the field is still
  settling (the flux falls 1.88 → 1.16 Jy over ~500 M, then recovers to ~2.2 Jy by ~1900 M). After it, M₃ is 0.04–0.07: in
  the observed range or a little above, as published GRMHD models tend to be (EHT 2022 Paper V). Mean flux below the preset's
  fitted 2.4 Jy: not refitted, as the swings are as large as the gap.

## 3-D gas, step 50 (performance): the warmed-up ring is kept on disk
- Profiling the radio view further found nothing cheap left: M87*'s jet sheath costs nothing measurable (trace 39 ms with or
  without it); the time is the flow's own synchrotron coefficients, which depend on each ray's Doppler shift, so they can't be
  computed once per position.
- Instead, the wait the app has every time: the 3-D gas's warm-up (thin ring 3.5 orbits; thick, for the radio view, 8 orbits,
  ~5 minutes of the app's gas budget). The ring is the same from its seed each time, so once past its warm-up the app writes it
  (cells and disc time) to Application Support/Black Hole/gas3d-{thin|thick}-<grid>-v50.bin (6.3 MB thin, 12.6 MB thick) and
  starts from it on the next launch, or the next switch between the views. Nothing about the physics changes.
- `--statecheck`: a thin ring warmed, saved, loaded into a fresh ring: same time (572.23 M), max cell difference 0, warm.
  `MHDDisc.stateVersion` keys the files: bump it whenever the ring's physics or set-up changes. `BH_NOSTATE` turns it off.

## 3-D gas, step 51 (feature): the radio view's flux, live in the readout
- In the radio view, the exposure-metering reduction (already run every frame) now sums T_b instead of luminance (the radio view
  has no exposure to meter: its white is TBREF), so the picture's total 230 GHz flux comes at no extra cost:
  S = (2kν²/c²) ⟨T_b⟩ Ω_view, Ω_view from the field of view, the distance and the hole's angular size. With the readout on (H), for
  a real hole (matched by mass to its preset): "M87* at 230 GHz: 0.51 Jy in view". With the 3-D gas on, it flickers with it.
- Checked against the per-pixel sum (`--flux`): M87* 0.511 = 0.511 Jy, Sgr A* 2.39 = 2.39 Jy. It's the flux *in view*: zoomed in,
  only what's on screen counts.

## 3-D gas, step 52 (feature): M87* with the corrected 3-D field, refitted
- R_high scan at the preset's n_e0 (2.4×10⁶), thick 3-D flow, 12 orbits: R_high 40 → 0.84 Jy, ⟨|m|⟩ 2.5% at 20 µas; 80 → 0.64 Jy,
  2.7%; 160 (the preset's) → 0.44 Jy, 12.3%. Hotter electrons give more flux but Faraday-depolarise it, as in EHT 2021 Paper VIII.
- Kept R_high 160 and β 10; n_e0 2.4 → 2.6×10⁶ (+8%) brings the flux to 0.5 Jy and adds a little Faraday rotation:

  | orbit | flux | ⟨|m|⟩ at 20 µas | net |m| | |β₂| | arg β₂ |
  |---|---|---|---|---|---|
  | 10 | 0.507 Jy | 9.9% | 0.9% | 0.095 | +9° |
  | 12 | 0.507 Jy | 11.5% | 1.1% | 0.110 | +5° |
  | 14 | 0.506 Jy | 11.0% | 0.0% | 0.104 | +10° |
  | EHT 2017 | 0.5 Jy | 5.7–10.7% | 1–3.7% | 0.04–0.07 | +129° to +163° (mirrored) |

  Flux right, ⟨|m|⟩ at the top of the range or just over, net |m| at the bottom or under, |β₂| ~1.5× too high, and the phase off
  as step 40 explained (a toroidal field; the EHT's pattern needs a strong vertical one). Unlike step 36's (void) fit, this
  needs only +8% density over the preset's own, fitted without the 3-D gas: the two now agree. The preset keeps 2.4×10⁶, as it
  serves the radio view without the 3-D gas too. `shots/34-m87-deep-fixed.png`.

## 3-D gas, step 53 (performance, no gain): the step kernels' threadgroup shape
- `BH_TG x,y,z` sets the 3-D gas's step threadgroups (x along r, the cells' fastest index, 32 B a cell). The thick ring (393k cells):
  8×8×4 (the default) 2.54–2.71 ms a step over three runs; 16×8×2 2.41–2.86; 16×4×4 2.60; 16×16×1 2.58; 32×4×2 2.80; 32×2×4 2.69;
  64×2×2 2.78. Thin ring: 8×8×4 1.43, 16×8×2 1.41. All within the runs' ±10% scatter: the shape doesn't matter. Kept 8×8×4.

## 3-D gas, step 54 (feature): ring diameter and central dip, against the EHT
- `--polstats` now also gives the ring: its diameter, where the image averaged round the hole peaks, and the depth of its central
  dip at 20 µas, f_c = the 20 µas image's brightness at the centre over that at the ring's radius (EHT 2019 Paper VI: M87* f_c
  below 0.1). `--jet x` overrides the preset's jet sheath; `BH_RINGPROF` prints the radial profiles.

  | | diameter | f_c at 20 µas | EHT |
  |---|---|---|---|
  | M87* (no 3-D gas / with it) | 39.5 / 37.5 µas | 1.25 / 1.18 | 42 ± 3 µas, f_c < 0.1 |
  | Sgr A* (no 3-D gas / with it) | 53.5 / 54.5 µas | 0.17 / 0.17 | 51.8 ± 2.3 µas |

- Sgr A*: diameter within ~1σ, a real dip. **M87*: the size is about right but there's no dip**: the shadow is filled.
- Why: with the jet sheath off, M87*'s flux is 6×10⁻⁸ Jy. At the preset's R_high = 160 the disc's electrons (β ~ 10) are too cold
  to shine at 230 GHz; all of the light is the funnel wall's (β = 0.1, T_e ≈ T_p), as in EHT 2019 Paper V's high-R_high models.
  Seen 17° off its axis, the wall's base in front of the hole lies over the shadow: the dark centre is ~12 µas across, filled at
  20 µas. The EHT's own high-R_high models keep a dip, so this sheath (n ∝ r⁻², from the horizon up, a fixed parabola) is too
  bright low down in front of the hole, or the disc too faint. Not tuned here; it's the next thing to look at for M87*.
  `shots/35-m87-ring.png`.

## 3-D gas, step 55 (feature check): no R_high gives M87* the EHT's central dip
- Scan without the 3-D gas (preset otherwise; at the EHT's 20 µas):

  | R_high | n_e0 | flux | diameter | f_c | ⟨|m|⟩ |
  |---|---|---|---|---|---|
  | 10 | 1×10⁶ | 3.79 Jy | 30.5 µas | 0.48 | 2.0% |
  | 20 | 1×10⁶ | 0.66 Jy | 35.5 µas | 0.63 | 0.9% |
  | 40 | 2.4×10⁶ | 1.03 Jy | 39.5 µas | 0.81 | 0.7% |
  | 160 (preset) | 2.4×10⁶ | 0.51 Jy | 39.5 µas | 1.25 | 2.6% |
  | EHT 2017 | | 0.5 Jy | 42 ± 3 µas | < 0.1 | 5.7–10.7% |

- Lower R_high lets the disc shine, but the centre stays filled (f_c ≥ 0.5), the ring shrinks to 30–35 µas, and Faraday rotation
  depolarises it. No R_high gives the EHT's dip: the cause is structural, emission lying in front of the shadow at 17° (the
  jet wall's base with R_high high; the thick flow's inner and plunging parts, ∝ r⁻¹·¹ all the way in, with it low). The EHT's
  GRMHD images keep a deep dip at the same inclination, so this analytic flow is too bright close in and in front of the hole.
  Not tuned towards the target: what would fix it is the flow's own structure near the hole (a density falling off inside the
  ISCO as the plunge empties it faster, and a funnel of the right width), which needs a published profile to follow.

## 3-D gas, step 56 (feature check): what fills M87*'s shadow
- `BH_SHEATHZ z` (diagnostics) cuts the jet wall's emission below height z. M87* preset, no 3-D gas:

  | wall emits from | flux | diameter | f_c |
  |---|---|---|---|
  | the horizon (as is) | 0.511 Jy | 39.5 µas | 0.93 |
  | 5 M | 0.029 Jy | 20.5 µas | 0.71 |
  | 10 M | 0.0008 Jy | 27.5 µas | 0.78 |

  ~95% of the 230 GHz light is the wall's base, below 5 M. The image (`shots/36-m87-filled-centre.png`, the centre ×2) is a broad
  annulus with a dark centre only ~6 µas in radius against the photon ring's ~20 µas: seen 17° off the axis, the wall's base in
  front of the hole (R_w = 1.6 r_h √(1 + z/r_h) ≈ 2.6–4 M across) projects 10–15 µas from the centre, inside the photon ring.
- In the EHT's GRMHD images the funnel inside σ = 1 is left out of the emission (2019 Paper V's σ_cut), and the light comes from
  the jet's boundary further out, fed by the disc. This wall model sits on that boundary but reaches down to the horizon in front
  of the hole. The fix would be to follow the published GRMHD jet-wall geometry (its width and where the wall's emission starts),
  not to cut it at a height chosen to fit; noted, not done.

## 3-D gas, step 57 (feature check): the EHT's σ_cut on the jet wall doesn't open M87*'s dip
- The wall now knows its magnetisation, σ = B²/4πρc² = 2θ_p(1 + 1/R)/β ≈ 5/r here, and `BH_SIGCUT s` leaves out its emission
  where σ > s, as the EHT's GRMHD images do (2019 Paper V, σ_cut = 1; Chael et al. 2019). Off by default.

  | σ_cut | n_e0 | flux | diameter | f_c |
  |---|---|---|---|---|
  | none | 2.4×10⁶ | 0.511 Jy | 39.5 µas | 0.93 |
  | 1 | 2.4×10⁶ | 0.023 Jy | 30.5 µas | 0.59 |
  | 1 | 8×10⁶ | 0.315 Jy | 30.5 µas | 0.60 |
  | 3 | 2.4×10⁶ | 0.493 Jy | 39.5 µas | 0.91 |

- σ_cut = 1 removes the wall inside r ≈ 5, which carried ~95% of the light, but what is left, the wall above, still projects
  onto the shadow at 17°: f_c stays ~0.6 as the density is raised, and the ring shrinks to 30 µas. So the cut is not what
  the EHT images have and this model lacks. Remaining published leads: the stagnation surface, where the funnel's plasma is
  loaded and splits into inflow and outflow (Kawashima et al. 2021; Ogihara, Kawashima & Ohsuga 2024 find ring images from it
  near pole-on), and a disc that shines at high R_high, which needs the disc's own magnetisation from the 3-D gas near the hole.

## 3-D gas, step 58 (performance, no gain): skipping the jet wall far from it
- The radio march: M87* 64 steps and 42 hot() calls a ray, Sgr A* 71 and 50 (`BH_HOTCOUNT`); polarisation costs ~2–3 ms of
  ~19 ms at 1200×800. The wall's code ran at every sample; it now skips beyond 5σ of the wall (`BH_SHEATHW`, density factor
  < 4×10⁻⁶): image identical (max pixel difference 0), flux 0.511 Jy both. Time, five alternating runs with the Compton agents
  sharing the GPU: 15.2–32.1 ms without, 15.4–32.1 ms with: no measurable gain (the branch diverges within the GPU's groups).
  Kept, as it changes nothing.

## 3-D gas, step 59 (feature): Sgr A* refitted with the corrected 3-D field
- The preset's n_e0 (1.9×10⁷, fitted without the 3-D gas) gives 1.87 Jy with it. Scan at orbit 12: 1.9×10⁷ → 1.87 Jy,
  2.2×10⁷ → 2.47 Jy, 2.5×10⁷ → 3.13 Jy. At 2.2×10⁷ (+16%):

  | orbit | flux | diameter | f_c | net |m| | ⟨|m|⟩ at 20 µas |
  |---|---|---|---|---|---|
  | 10 | 2.54 Jy | 54.5 µas | 0.12 | 4.5% | 19.7% |
  | 12 | 2.47 Jy | 54.5 µas | 0.13 | 1.6% | 22.6% |
  | 14 | 2.54 Jy | 54.5 µas | 0.12 | 0.6% | 21.1% |
  | EHT 2017 | 2.4 Jy | 51.8 ± 2.3 µas | dip | | |

- Flux right, the ring ~1σ larger than measured, a clear dip. Both presets' 3-D fits now sit within 8% (M87*) and 16% (Sgr A*)
  of the densities fitted without the 3-D gas, so the presets are left as they are. The flux varies over the light curve
  (step 49: 1.2–2.2 Jy at 1.9×10⁷), so a single moment's fit is only indicative. I haven't compared the polarisation with the
  EHT's 2024 Sgr A* results here. `shots/37-sgra-deep-fit.png`.

## 3-D gas, step 60 (performance, no gain): shader compile and specialisation
- `BH_STATS` now prints the shader compile times. The library itself compiles in 3–4 ms; specialising the kernels for a set of
  settings takes 74–398 ms the first time it is seen and ~2 ms after, from Metal's own shader cache (kernels already compile in
  parallel, and a settings change does it in the background, keeping the old stages until the new are ready). Nothing to gain:
  the only wait is the first time a combination of settings is used, once per machine.

## Corona: Comptonized X-ray spectrum
The thin disc's corona took a share f of the power (Duras et al. 2020, `Accretion.coronaFraction`) but had no spectrum. Now
`KerrPhysics/Corona.swift` computes it from the disc's own seed photons; nothing in it is fitted to quasar X-ray data.

**Method.**
- Energy balance: the two-phase slab disc–corona model (Haardt & Maraschi 1991, 1993). The corona covers the disc inside R_c = 10 r_g
  (quasar X-ray sizes from microlensing: Morgan et al. 2012, Chartas et al. 2016; Fabian et al. 2015's coronal radius; the renderer's
  lamp is at the same height), widened if the rings there release less than f L. It draws f L from those rings; they give out the rest
  as seed photons, all of which cross the corona. Half the corona's output goes back down; albedo a = 0.15 (George & Fabian 1991) is
  reflected, the rest re-emitted as more seed (the irradiation feedback). So L_out = 2 L_cd/(1 + a), L_seed = L_out − f L, A = L_out/L_seed
  (f → 1: HM91's photon-starved A = 2/(1 − a)). The inner rings' temperatures are scaled alike so they give out L_seed.
- Spectrum: the steady non-relativistic Kompaneets equation with escape after τ(1 + τ/3) Thomson times, the equation behind nthcomp
  (Zdziarski, Johnson & Magdziarz 1996; Życki, Done & Smith 1999), solved directly on 640 cells in ln(hν/kT_e) with Chang & Cooper (1970)
  differencing (Wien equilibrium exact on the grid, photons conserved to round-off), seeded with the inner rings' black bodies.
- Assumed: kT_e = 100 keV (typical measured coronal temperatures near the pair thermostat: Fabian et al. 2015; Ricci et al. 2017, 2018).
  Derived: τ (the one whose amplification is the energy balance's A, by bisection), and from the spectrum Γ (2–10 keV), the 1/e cutoff,
  L_2keV, L_2500Å, α_ox = 0.3838 log(L_2keV/L_2500), L(2–10 keV). The outward SED is the disc beyond R_c plus half the corona's output.
- Not included: Klein–Nishina and relativistic corrections to the Kompaneets equation, the reflected spectrum's shape (its energy is
  reported), light bending and redshifts, the soft excess's warm corona, pairs.

**CLI and HUD.** `BlackHole --qsed [--kte keV] --look '{"mass":…, "spin":…, "supply":…}'` prints ν L_ν from 10¹⁴ Hz to 1 MeV and Γ, kT_e,
τ, y, A, f, L_2keV, L_2500Å, α_ox, L(2–10), L_bol/L(2–10), beside the observed relations (with no supply, the supply giving the `light`
setting). The settings go through `sane` as for stills. The on-screen readout (H) adds the corona's L(2–10 keV) and Γ after the blue magnitude.

**Tests** (`CoronaTests`, 7; suite 134, all pass): ZJM96's Γ equals the Kompaneets index for y = 4θτ(1 + τ/3) (Rybicki & Lightman eq. 7.76);
τ ≫ 1 limit has Sunyaev & Titarchuk's (1980) form, γ_ZJM/γ_ST → 9/π²; the solver's power law matches the analytic Γ to 0.03 for
τ = 0.3–2, θ = 0.1–0.4; photons conserved to 10⁻⁹, Wien mean energy 3kT_e at τ = 150; L_out = A L_seed = L_seed + f L, and the outward
SED plus reflection integrates to the disc's luminosity to 1%; the seed disc spectrum integrates to the ring sum; no spectrum with a hot flow.

**Comparison (spin 0.6, λ = 0.1, kT_e = 100 keV).**

| | 10⁸ M☉ | 10⁹ M☉ | observed |
|---|---|---|---|
| f, A, τ, y | 0.25, 1.52, 0.39, 0.34 | 0.25, 1.52, 0.38, 0.34 | |
| Γ (2–10 keV) | 3.24 | 3.25 | 1.80 (Shemmer et al. 2008), 1.95 (Brightman et al. 2013) |
| cutoff (1/e) | 393 keV | 393 keV | ~100–300 keV, median ~200 (Ricci et al. 2017, 2018) |
| L_2500Å (erg/s/Hz) | 1.65×10²⁹ | 2.75×10³⁰ | |
| L_2keV (erg/s/Hz) | 7.2×10²⁴ | 3.4×10²⁵ | 5.3×10²⁵, 3.2×10²⁶ (Lusso & Risaliti 2016, ±0.24 dex) |
| α_ox | −1.67 | −1.89 | −1.39, −1.56 (Just et al. 2007) |
| L_bol/L(2–10) | 537 | 1150 | 19 (Duras et al. 2020) |

Γ against λ (10⁸ M☉, spin 0.6): 2.90 at 0.05, 3.24 at 0.1, 4.05 at 0.3, 5.47 at 1 (below λ ≈ 0.03 a hot flow replaces the inner disc).
kT_e = 50 / 200 keV: Γ 3.25 / 3.23 (τ 0.71 / 0.21), cutoff 204 / 773 keV. Spin 0: R_c = 10.5 M, A = 2.31, Γ = 2.55, α_ox = −1.49;
spin 0.95: A = 1.28, Γ = 4.06.

**What it says.** The signs come out right: Γ steepens as λ rises (because Duras' f falls), α_ox steepens with L_2500, and the 10⁹ M☉
quasar is X-ray weaker relative to its UV. The magnitudes don't: the slab is photon-rich, A ≈ 1.5, so Γ ≈ 3.2 instead of ~2, the 2–10 keV
light is 10–30× too faint for the corona's share of the power, and α_ox is 0.3 too steep. This is the known failing of a uniform slab over
a disc that gives out most of its light under the corona (Haardt & Maraschi 1993 needed f → 1; Stern et al. 1995 found slabs too soft):
Γ ≈ 2 needs A ≈ 3–10, i.e. a corona that intercepts a small share of the seed photons (patchy: Haardt, Maraschi & Ghisellini 1994;
or compact and above the disc, as the renderer's lamp). Not changed here: choosing that covering factor would be tuning. It also means
`coronaFraction`'s premise (a Γ ≈ 2 power law from 0.1 keV) and this model's spectrum disagree; the corona's share f is still Duras',
but the 2–10 keV light it predicts is not. The cutoff (~4 kT_e here, non-relativistic Wien hump) follows the assumed kT_e, so its
agreement with Ricci et al. is not a test.

## Corona check (feature): the comparison relations, checked against the literature
- Just et al. 2007, α_ox = −0.140 log L_2500 + 2.705: confirmed (as quoted by later papers; σ_int ≈ 0.11).
- Γ–λ_Edd: slopes confirmed, Shemmer et al. 2008 0.31 ± 0.01, Brightman et al. 2013 ~0.3 (Risaliti et al. 2009 find ~0.6);
  the intercepts 2.11 and 2.27 were not found, so the Γ targets are approximate. Any of them puts Γ near 2 at λ = 0.1, so the
  model's Γ ≈ 3.2 is still off.
- L_2keV–L_2500, "Lusso & Risaliti 2016, γ = 0.642, β = 6.965": not confirmed. γ = 0.642 ± 0.024 is a 2025 refit (arXiv
  2504.10862, β = 6.877 at z = 0); the 2016 paper's own values weren't found. The L_2keV comparison is approximate; α_ox (Just)
  gives the same verdict independently: the model is X-ray weak. `--qsed` now says which coefficients are unchecked.

## Performance: the corona's solve off the main thread
- The readout's corona line (2–10 keV, Γ) solved the Kompaneets equation on the main thread each time its inputs changed:
  32 ms (`BH_STATS` with `--qsed`), a whole 30 fps frame per slider tick while dragging the mass, spin or supply. It now
  runs in the background, one at a time and only for the latest settings, and the readout shows the last finished result
  meanwhile. Stills solve it first, synchronously, so their printed readout is unchanged.

## Corona (feature): a compact corona, the geometry X-ray reverberation measures
- `--lamp h,R_s` (with `--qsed`) replaces the slab with a sphere of radius R_s at height h (r_g) above each face, where X-ray
  reverberation lags (h ≈ 3–10 r_g: Fabian et al. 2009; Kara et al. 2016) and microlensing (≲ 10 r_g) put quasar coronae. In flat
  space it intercepts R_s² h/d³ of each disc patch's light, irradiates the disc as a lamppost (h/4πd³), and intercepts the
  reprocessed light again; energy balance gives L_out = (S₁ + fL/2)/(1 − S₂). Same corona share f, same kT_e. New test: energy
  conserved, and a smaller corona is more photon-starved (harder). 135 tests pass.
- 10⁸ M☉, 0.5 M☉/yr, spin 0.6 (Γ observed ≈ 2; α_ox from Just et al. 2007 ≈ −1.4):

  | corona | A | τ | Γ | α_ox |
  |---|---|---|---|---|
  | slab (default) | 1.29 | 0.26 | 4.01 | −1.94 |
  | h 10, R_s 10 | 1.36 | 0.31 | 3.68 | −1.81 |
  | h 10, R_s 5 | 2.53 | 0.64 | 2.47 | −1.41 |
  | h 5, R_s 3 | 3.54 | 0.76 | 2.26 | −1.38 |
  | h 10, R_s 3 | 5.30 | 0.87 | 2.11 | −1.39 |
  | h 3, R_s 2 | 6.60 | 0.93 | 2.04 | −1.40 |

- The slab's failure is its geometry: a corona a few r_g across, at the heights reverberation measures, sees few enough of
  the disc's photons that Γ ≈ 2.0–2.5 and α_ox ≈ −1.4 follow, as observed, with nothing tuned to them. The size R_s isn't
  measured separately from h, so the slab stays the default and the compact corona is an option; light bending, which
  focuses its light onto the inner disc and would soften it somewhat, is left out.

## Performance: the corona solve 25 → 5 ms (the self-gravitating radius)
- Timing the corona's stages (`BH_STATS` with `--qsed`): the Kompaneets solve, seed and spectrum took < 1 ms; 25 ms was
  `Accretion.selfGravityRadius`, walking out from 20 M in steps of ×1.05 (~120 vertical-structure solves). It now brackets the
  first crossing in steps of ×2 and bisects to the same 0.1% (~18 solves), falling back to the walk if not bracketed. A new test
  checks it against the walk over masses 10⁶–10¹⁰ M☉, supplies 0.001–50 M☉/yr and spins −0.9 to 0.998: within 0.3%.
- Also (no measurable gain, kept): the bisection for τ is now Illinois regula falsi (~10 solves, was 62); the disc's ring
  fluxes take the efficiencies once per disc, not once per ring (bit-identical); black-body sums skip hν/kT > 100.
- The corona solve takes 4–5 ms (was 32); outputs change by ≤ 0.1% (the outer edge's 0.1%). The same radius serves the
  supply-to-disc step when the app's mass or supply changes, and the disc spectrum. 136 tests pass.

## 3-D gas, step 61 (feature check): Sgr A*'s polarisation against EHT 2024 Paper VII
- EHT 2024 Paper VII (ApJL 964, L25), as quoted by its companion papers: image-averaged net |m| ≈ 5%, resolved ⟨|m|⟩ ≈ 25%,
  peaking at ~40% in the ring's west; a spiral EVPA pattern. Step 59's fit (n_e0 2.2×10⁷, 3-D gas, orbits 10–14):

  | | net |m| | ⟨|m|⟩ at 20 µas | ⟨|m|⟩ unblurred |
  |---|---|---|---|
  | here | 0.6–4.5% | 19.7–22.6% | 37–41% |
  | EHT 2024 | ≈ 5% | ≈ 25% | peak ≈ 40% |

- The resolved polarisation is close (≈ 0.8–0.9 of the EHT's) and the net is at or below the EHT's, varying from moment to
  moment as Sgr A*'s own does. Unlike M87* (step 40), nothing here asks for a strongly vertical field. The EHT's β₂ for Sgr A*
  wasn't found in the quotes, so the pattern's phase isn't compared. The unblurred ⟨|m|⟩ isn't the same quantity as the EHT's
  peak, only a similar scale.

## Synchrotron self-Compton spectrum of the hot flow
- New `KerrPhysics/Comptonization.swift`, `--sed` (with `--preset`, after `--ne0`/`--rhigh`/`--jet`; `--sedgrid nR,nTh,nDir`,
  `--sedpackets N`, `--sedseed s` for the Monte Carlo). It takes the radio view's own plasma, the shader's `hot()` term by term
  (n ∝ r⁻¹·¹ with its Gaussian height and funnel, T_e from R(β), B from β, the plunge's thinning, the jet sheath; clumps at their
  median, no hotspot), out to HOTRMAX = 60 M, and gives ν L_ν from 1.15×10⁸ to 2.3×10²² Hz (0.1 dex, 230 GHz a bin centre).
- Method. Flat space, angle-averaged (as 1-D ADAF spectra: Narayan & Yi 1995; Manmoto, Mineshige & Kusunose 1997), axisymmetric.
  - Unscattered light: the formal solution of dI/ds = j − (α + n σ_hot) I on parallel rays (8 directions × 96 × 48 impact points),
    thermal synchrotron as the shader's (Mahadevan, Narayan & Yi 1996 emissivity, Kirchhoff/RJ absorption, nothing below Θ = 0.08)
    plus thermal bremsstrahlung (e–i Stepney & Guilbert 1983, e–e Svensson 1982, as fitted by Narayan & Yi 1995 eqs. 3.4–3.8,
    spectrum their eq. 3.21). Exact however optically thick (a first, emitter-based version let thick light out at the flow's sharp
    edge at 60 M: 300× the blackbody limit at 10⁸ Hz; now tested against the blackbody and thin limits).
  - Scattering: Monte Carlo after Pozdnyakov, Sobol & Sunyaev 1983 as in grmonty (Dolence et al. 2009): seed photons from points in
    a 128 × 128 (r, θ) grid, 12 directions each, all frequencies at once, attenuated by absorption; the share that scatters is
    forced to (PSS83's weights) at a point drawn along the path; Maxwell–Jüttner electrons (Sobol's sampler for Θ > 0.5, a
    gamma-mixture rejection below), Klein–Nishina in the electron frame, the thermally averaged Klein–Nishina cross-section
    tabulated (grmonty's hotcross); every order followed until its energy is < 10⁻⁹ of the start. Packets are kept at about one
    energy (Russian roulette / splitting, 4×10⁶ in all): without that the X-rays came from a few heavy packets off the hottest
    sheath gas (2–10 keV varied 6× between seeds); now ~±25% for M87*, a few % for Sgr A*. ~10 s (Sgr A*), ~25 s (M87*).
- Tests (`ComptonizationTests`, 9; full suite 136/136 pass): Klein–Nishina limits; σ_hot → σ_T for soft photons and → σ_KN for cold
  electrons, table vs quadrature 1%; ⟨γ⟩ of the sampler = K₁/K₂ + 3Θ (Θ 0.05–50, 4σ); mean gain per scattering = 4Θ K₃/K₂ (Θ 0.05–10,
  4σ; → 4Θ + 16Θ² at both ends) and the recoil 4Θ − ε off cold electrons; bremsstrahlung continuous at Θ = 1, non-relativistic
  Gaunt factor 1.1–1.5 against Rybicki & Lightman 5.15b, spectrum integrating to q_br; the shader's absorption = Kirchhoff on MNY96;
  the plasma = `Synchrotron.Flow`; a point source in a τ = 0.01 sphere: e^−τ unscattered (10⁻⁴), first order (1 − e^−τ)A (3%),
  the share scattering again = an independent geometric calculation (3%), and α = −ln p / ln A from the per-order shares and gains
  to 20% (the gain of photons that scatter again is ~10–20% above A: they were turned back through large angles; the RL argument
  ignores that); a uniform sphere: 4π²R²B_ν where thick, (4/3)πR³ 4πj_ν where thin (3%).
- Results (preset inputs, nothing tuned; the 230 GHz density was set before, by the ray-traced picture):

  | | Sgr A* model | Sgr A* observed | M87* model | M87* observed |
  |---|---|---|---|---|
  | 230 GHz, ray-traced (`--flux`) | 2.34 Jy | 2.4 Jy (EHT 2022) | 0.53 Jy | 0.5 Jy (EHT 2019) |
  | 230 GHz, `--sed` (angle-avg / at the inclination) | 3.36 / 3.63 Jy | | 0.59 / 0.61 Jy | |
  | 2.2 µm | 0.009 mJy | ~1 mJy mean (GRAVITY Collaboration 2020) | 0.017 mJy | |
  | 2–10 keV | 1.9×10³⁰ erg/s (Compton 1.6, brems 0.3) | 3–4×10³³, mostly extended (Baganoff 2003; Wang 2013) | (4–7)×10³⁹ erg/s, Compton | ≲ 4×10⁴⁰, jet-dominated |
  | total | 1.7×10³⁵ erg/s (Compton 1.1×10³³) | | 4.0×10⁴¹ erg/s (Compton 2.7×10⁴⁰) | |
  | midplane τ_es (r ≤ 60 M) | 1.9×10⁻⁵ | | 4×10⁻³ | |

  Sgr A* ν L_ν (erg/s): 2.3×10⁹ Hz 1.8×10³⁰; 2.3×10¹⁰ 1.8×10³³; 2.3×10¹¹ 6.3×10³⁴; 2.3×10¹² 1.5×10³⁴; 2.3×10¹³ 4.9×10³¹;
  2.3×10¹⁴ 1.4×10³² (first-order Compton); 2.3×10¹⁵ 2.4×10³²; 2.3×10¹⁷ 1.6×10³⁰; 2.3×10¹⁸ 1.5×10³⁰; 2.3×10²⁰ 1.5×10³¹ (bremsstrahlung,
  kT ≈ 10 MeV); 2.3×10²² 3×10²⁵. M87*: 2.3×10⁹ 5.1×10³⁵; 2.3×10¹⁰ 1.2×10³⁹; 2.3×10¹¹ 4.6×10⁴⁰; 2.3×10¹² 9.8×10⁴⁰; 2.3×10¹³ 2.0×10⁴⁰;
  2.3×10¹⁴ 4.4×10³⁸; 2.3×10¹⁶ 1.5×10³⁹; 2.3×10¹⁷ 4.3×10³⁹; 2.3×10¹⁸ 3.7×10³⁹; 2.3×10²⁰ 3.8×10³⁷; 2.3×10²² 4.6×10³⁷.
- Reading it. 230 GHz: the flat-space, angle-averaged flux is 1.4× (Sgr A*) and 1.1× (M87*) the ray-traced one: the same plasma,
  without light bending, gravitational redshift, Doppler boosting, the clumps or the picture's 200 µas field. Sgr A*'s NIR is 100×
  short of the observed mean: its electrons (Θ ≈ 10–100) are hot enough that first-order Compton dominates from 10¹³ Hz up, but
  τ ~ 10⁻⁵ is far too thin for much of it; the observed NIR is generally modelled as non-thermal electrons (Yuan, Quataert & Narayan
  2003), which this flow doesn't have. Its X-rays, 2×10³⁰ erg/s, are 2000× short of Chandra's quiescent 3–4×10³³, which is mostly
  extended thermal emission from hot gas out near the Bondi radius (~10⁵ M; Baganoff et al. 2003; Wang et al. 2013), far outside this flow's 60 M; the inner flow's
  own share is not in conflict. M87*: the Compton X-rays, (4–7)×10³⁹ erg/s, sit below the core's ≲ 4×10⁴⁰ bound (which the jet
  dominates), with most of the scattering in the hot jet sheath (Θ up to ~130). Gamma rays from both are second-order Compton and
  bremsstrahlung at ≲ 10³⁸ erg/s.
- Not included: general relativity and bulk-flow Doppler shifts on the spectrum (the hot flow's orbital speeds and the sheath's
  outflow), free–free absorption, non-thermal electrons, the flow beyond HOTRMAX.

## Performance: the hot-flow spectrum's Monte Carlo, ~20% faster
- `BH_CTIME` times `--sed`'s stages. M87*: unscattered rays 3.9 s, pass 0 5.0 s, pass 1 14.1 s. Pass 0 marched every seed ray
  only to set E₀, the packets' energy, which decides how finely the energy is split, not what it adds up to. It now takes every
  16th site's estimate ×16: 0.29 s (Sgr A*: 0.12 s). Pass 1 is unchanged.
- M87*'s 2–10 keV over four seeds: before 7.05, 5.11, 5.40, 5.84 (mean 5.85); after 4.61, 4.82, 5.76, 6.00 (mean 5.30), ×10³⁹
  erg/s: the means differ by about one standard error, as seed noise alone would. Sgr A*'s 1.90×10³⁰ is unchanged to 1%.

## Hot-flow spectrum check (feature): Sgr A*'s near-infrared against GRAVITY 2020
- The comparison's ~1 mJy is confirmed: GRAVITY Collaboration 2020 (A&A 638, A2, "The Flux Distribution of Sgr A*") give a
  dereddened median of 1.1 ± 0.3 mJy at 2.2 µm, and fluxes below 0.1 mJy are hardly ever seen. `--sed`'s 0.009 mJy is ~120×
  below the median and ~10× below the faintest states: a thermal-only flow can't make Sgr A*'s infrared, at any moment.
  That is the published conclusion too: its NIR needs a non-thermal tail on the electrons (e.g. κ distributions in the jet
  sheath, Davelaar et al. 2018, from reconnection, as in PIC simulations). Adding one needs its share and slope from such
  a published prescription; noted, not done.

## Performance: the hot-flow spectrum's coefficients, K₂(1/θ) once a cell
- Each step of every ray worked out synchAlpha twice a frequency (emission and absorption), each time with the Bessel
  function K₂(1/θ), though only the frequency changes along the bins. Now the cell's part (K₂, ν_c θ², the prefactor) is
  taken once a step, in the unscattered rays and in pass 1's seed rays alike. Output identical (`--sed` for Sgr A*, every
  printed line but the run time).
- Times, with the machine heavily loaded (load average 60–73, so indicative): stage 1 3.9 → 1.0–1.2 s; Sgr A* in all
  ~12 → ~8 s. The Compton tests pass.

## Corona (feature): the compact corona's light bent by the hole
- `Lamppost` (KerrPhysics) traces photons from a source on the axis at height h, isotropic in its static frame, along Kerr
  geodesics (Kerr.geodesicRHS, as Returning does) to the disc, the hole or infinity: the shares, the reflection fraction
  R = (onto the disc)/(escaping) as Dauser et al. (2016) define it, and the energy each disc ring's gas receives.
  New test: shares sum to 1; a source at 100 M above a large disc sees R = 1 ± 0.08; R rises as it comes down onto a hole
  of spin 0.998: h 20 → 1.17, 10 → 1.44, 5 → 2.06, 3 → 3.25, 2 → 5.80 (hole 0.3–14% at h 2–3), the light bending of
  Miniutti & Fabian (2004) and Dauser et al. (2013, 2016). Their exact values aren't compared here.
- `--lamp` now uses it for the corona's light onto the disc (`--flatlamp` for flat space); what the disc sends back up stays
  flat. Γ moves by +0.01 to +0.05 (softer, as bending predicts): with a compact corona most seed photons are the disc's own,
  not its returned irradiation, so the geometry's Γ ≈ 2.0–2.5 (spin 0.6) and 2.4–3.0 (spin 0.9) stand. 146 tests pass.

## Performance (no gain): checking the 3-D gas's step length less often
- The thick 3-D ring rechecks its time step every 10 steps (`BH_CHUNK`). Every 20 saves 2–4% of GPU time a step
  (2.51 → 2.47 ms, then 1.41 → 1.35 ms once the load dropped): within the noise, and the comment there records why 10
  was chosen (the speeds jump ~10% within 20 steps as the MRI saturates). Left at 10.

## M87* (feature): a magnetically arrested disc, and a correction to the central-dip comparison
- **Where M87*'s light came from.** With the preset's β₀ = 10 and R_high = 160, the hot flow's electrons are cold
  (R ≈ 160 at β = 10): the disc alone gives 6×10⁻⁸ Jy, so all the 230 GHz light was the jet wall's (`--jet 0` checks).
- **MAD.** The EHT's polarimetry favours a magnetically arrested disc for M87* (2021 paper VIII), and MAD simulations hold
  β of order unity in the inner disc (McKinney, Tchekhovskoy & Blandford 2012). With β₀ = 1 the same R_high gives
  R ≈ 80 at the midplane, so the disc's electrons are hot enough to shine. Presets now carry β₀ (`Source.beta0`, default 10);
  M87*'s is 1, its density refitted to 0.5 Jy (n_e0 2.4e6 → 5.45e5). Sgr A* unchanged.
- **Result (`--preset "M87*" --flux --polstats`):** 0.503 Jy, ring 41.5 µas (EHT 42 ± 3; was 36.5), f_c 0.29 (was 0.57);
  net |m| 0.6%, ⟨|m|⟩ 1.3% at 20 µas, β₂ 0.003. The ring and dip now match; the polarisation is still far too low
  (EHT net 1–3.7%, ⟨|m|⟩ 5.7–10.7%, β₂ 0.04–0.07): the parametric field is toroidal, and step 40 found the EHT's pattern needs
  the strong vertical field of a MAD, which it lacks. β₀ = 2 already brings the dip back (f_c 0.46–0.49).
- (Since then `--polstats` fits a crescent, whose f_c can be compared with the EHT's; the f_c in these notes are the blurred image's.)
- **Correction.** I compared f_c with the EHT's "under 0.1". That was wrong: f_c here is the 20 µas-blurred image's centre
  over its value at the ring radius, and blurring alone fills an empty ring's centre. An infinitely thin, empty ring gives
  f_c = 0.29 at 42 µas (0.36 at 40, 0.22 at 44; checked numerically). So 0.29 is an empty centre, 0.57 was a filled one, and
  Sgr A*'s 0.08 at 53.5 µas (empty-ring value ≈ 0.06) is empty too. The EHT's f_C is from model fits, not this image measure.

## Template quasar
- Panel → Radio view → "Real black holes" → "Template: a quasar" (and `--quasar` for stills): a 10⁹ M☉ hole at spin 0.9, fed
  5 M☉ a year, gas out to 1000 M, no flux carried in, seen from 1400 M at 20° above the plane, overlays off. Inputs only;
  the physics gives 0.46 L_Edd (0.23 of Eddington's feeding rate), 5.8×10⁴⁶ erg/s, a thin disc to the ISCO, Toomre Q < 1
  beyond 1231 M, and an absolute magnitude of −25.5 at 4400 Å. `shots/39-template-quasar.png`.

## Performance (measurement): the bright quasar's frame at full size
- The template quasar's settings (10⁹ Suns, spin 0.9, 5 Suns a year, disc to 1000 M), 1788 × 1118, one sample a pixel,
  three runs with the machine lightly loaded: trace 7.9–11.3 ms, shade 3.3–4.4 ms, ~11–16 ms a frame: half the 33 ms of
  30 fps, so no change made. The corona's light-bending tracer (`--lamp`) costs ~0.01 s a spectrum.

## M87* (feature check): what scrambles the MAD preset's polarisation
- Vertical field share (`vert`, default 0.5), MAD preset, 0.503 Jy, ring 41.5 µas throughout:
  | vert | ⟨|m|⟩ at 20 µas | |β₂| | arg β₂ |  — with Faraday off (test only): ⟨|m|⟩₂₀, |β₂|, arg β₂ |
  | 0   | 1.9% | 0.015 | +18°  | 13.5%, 0.124, +30°  |
  | 0.5 | 1.3% | 0.003 | +37°  | 11.6%, 0.102, +31°  |
  | 3   | 1.1% | 0.006 | +88°  | 15.0%, 0.098, +141° |
  EHT 2017: ⟨|m|⟩₂₀ 5.7–10.7%, |β₂| 0.04–0.07, arg β₂ about −163° to −127° (2021 papers VII, VIII).
- So the emission's own pattern is in range (too polarised, if anything) and Faraday rotation inside the flow scrambles it:
  with R_high 160 the midplane electrons are cool (R ≈ 80 at β = 1), and ρ_V ∝ n B K₀/K₂(1/Θ) is strong. No vertical share
  brings the angle to the EHT's: the nearest, +141° at vert 3 without Faraday, is still ~60° off. Nothing changed: the fix is
  the field and electron temperatures of an actual MAD (the 3-D gas, steps 34–52), not a parameter chosen to land on −145°.

## Performance: the radio view's hot flow ends at 30 M (and a correction: f_c depends on resolution)
- The hot flow was evaluated out to 60 M (`HOTRMAX`), with the fine steps of the flow out to 62 M. At 500 px the 230 GHz
  picture beyond 30 M adds nothing to M87* (0.488 Jy either way, same ring, f_c, polarisation) and 1.6% to Sgr A*
  (2.48 → 2.44 Jy; ring, f_c, β₂ unchanged). Now 30 M by default (`BH_HOTRMAX` to change), and the fine steps end with it
  (HOTRMAX + 2). M87* at 1788 × 1118: trace 31–32 → 26–27 ms, under the 33 ms of 30 fps.
- **Correction to the MAD entry above.** Its f_c = 0.29 ("an empty centre") was an artefact of 200 px images (1 µas
  pixels): f_c is 0.29 at 200 px, 0.43 at 300, 0.57–0.58 at 400–800, so it converges at 0.58: M87*'s centre is still
  filled, now by the disc itself (with the disc hot enough to shine, the jet adds nothing: `--jet 0` and `--jet 1` match).
  The ring, 39.5–41.5 µas, and the flux, 0.488–0.503 Jy, do converge. Sgr A*'s f_c is 0.08 at 200 px and 0.15–0.17 at
  500 px. The old β₀ = 10 preset was worse than thought: 0.5 Jy at 200 px but 3.38 Jy at 600 px (its light came from the
  narrow jet wall, under-sampled), ring 32.5 µas, f_c 0.67. Use ≥ 400 px for `--polstats` and `--flux` from here on.

## Hot-flow spectrum (feature): κ electrons, the published reconnection tail
- `--sed --kappa [--kappa-eps ε] [--kappa-rinj r] [--kappa-where all|jet]` (`Comptonization.Kappa`, `KappaModel`). Without
  `--kappa` everything is thermal as before (Sgr A*'s `--sed` output re-checked line for line: 3.36 Jy, 0.00888 mJy, 1.9×10³⁰).
- The electrons, from papers only (sources read, not recalled: the arXiv sources of each):
  - distribution: relativistic κ, dn/dγ = N γ(γ² − 1)^½ (1 + (γ − 1)/κw)^−(κ+1) (Xiao 2006; Pandya, Zhang, Chandra & Gammie 2016
    eq. 9), p = κ − 1, κ → ∞ is Maxwell–Jüttner at Θ = w.
  - synchrotron j_ν and α_ν: Pandya et al. 2016 §5.3 (arXiv 1602.08749, ApJ 822, 34), Stokes I: J_lo = X_κ^⅓ sinθ 4πΓ(κ − 4/3)/
    (3^{7/3}Γ(κ − 2)), J_hi = X_κ^−(κ−2)/2 sinθ 3^{(κ−1)/2}(κ − 2)(κ − 1)/4 Γ(κ/4 − ⅓)Γ(κ/4 + 4/3), x = 3κ^−3/2; A_lo = X_κ^−⅔ 3^⅙
    (10/41) 2π (wκ)^{κ−10/3} (κ − 2)(κ − 1)κ/(3κ − 1) Γ(5/3) ₂F₁(κ − ⅓, κ + 1; κ + ⅔; −κw), A_hi = X_κ^−(1+κ)/2 (π^{3/2}/3)(κ − 2)
    (κ − 1)κ/(wκ)³ (2Γ(2 + κ/2)/(2 + κ) − 1)((3/κ)^{19/4} + 3/5), x = (−7/4 + 8κ/5)^−43/50; bridged (lo^−x + hi^−x)^−1/x;
    X_κ = ν/(ν_c (wκ)² sinθ). Cross-checked against symphony's `kappa_fits.c` (its (2π)²/(wκ)^{16/3−κ} n e/(B sinθ) X^−5/3 is the
    same A_lo; ₂F₁ by the same 1/(1 − z) connection formula, whose first part is closed-form here). Averaged over the angle to
    the field (as the thermal MNY96 coefficients are): tables of J̄(ν/ν_c(wκ)², κ) and of the absorptivity's shape, 0.3%.
    Not Kirchhoff: j and α separately.
  - κ: Ball, Sironi & Özel 2018 eq. 5 (arXiv 1803.05556), p = 1.8 + 0.7/√σ + 3.7σ^−0.19 tanh(23.4σ^0.26 β), κ = p + 1, with
    the flow's σ = B²/4πn m_p c² and plasma β, as Davelaar et al. 2019 eq. 7 and Fromm et al. 2022 eq. 7 use it. (Ball et al.
    fit 0.1 < σ < 7.2, β < 1.5, with β their proton β; the GRMHD papers plug in the fluid's.)
  - width: Davelaar et al. 2019 (arXiv 1906.10065) eqs. 3–6, 3κ/(κ − 3) n w = 3nΘ_e + ε̃ B²/8π, so w = (κ − 3)/κ Θ_e + ε̃
    (κ − 3)/(6κ)(m_p/m_e)σ, ε̃ = ε ½(1 + tanh(r − r_inj)). Published ε: Davelaar et al. 2019 0 and 0.015 (r_inj = 10 r_g);
    Fromm et al. 2022 (arXiv 2111.02518) 0, 0.25, 0.5, 0.75, 1 (r_inj = 10 M; their comparisons 0 and 1). Run here: 0, 0.015, 1.
  - where: default the flow and the jet sheath (Davelaar et al. 2019: κ "into the disk and jet sheath"); `--kappa-where jet`
    the sheath only (Fromm et al. 2022). In both, κ only where 3 < κ ≤ 8, thermal elsewhere (Fromm et al. 2022 §2.3: the
    fits' range); this flow has no σ > 5 spine (its funnel is empty), Davelaar's other cut.
  - Compton: the scattering electron is drawn from the κ distribution (a Lomax-envelope rejection sampler); the scattering rate
    stays the thermal σ_hot(Θ_e) table (equal in the Thomson limit, n σ_T). Packets' splitting uses the thermal gain (only a
    variance choice).
  - No cooling break or γ_max (none in the fits; Davelaar et al. 2019 discuss one for M87's optical).
- Tests (`KappaTests`, 8; full suite 153/153): Ball's limits (σ = 1, β → 0: κ = 3.5; p → 1.8 + 0.7/√σ); w ↔ the energy
  equation; ⟨γ⟩ → 3κw/(κ − 3) for κw ≫ 1 (Davelaar's eq. 3) by quadrature, and the sampler's mean (5σ) and tail share above
  100κw (5σ); ₂F₁'s series = connection formula (10⁻⁵); κ → ∞: J_lo = the thermal low-frequency J exactly, and the
  low-frequency source function j/α = 2ν²kw/c² to 2.5% (0.979 for w → ∞, the fits' constants; 1.018 at w = 10); J_hi = the
  power-law emissivity of the tail n(κ − 2)(κ − 1)κ^{κ−1}w^{κ−2}/2 γ^−(κ−1) exactly (1e-9), the fits' slopes −(κ − 2)/2 (j) and
  −(κ + 3)/2 (α); tables vs quadrature and vs a 4000-point sphere average of the fits (0.3%); a uniform κ sphere: thin
  (4/3)πR³ 4πj̄, thick 4π²R² j̄/ᾱ (3%); the hot flow thermal unless asked, κ only in 3 … 8, w = (κ − 3)Θ_e/κ at ε = 0.
  (Pandya's A_hi is a fit, not the power-law asymptote: it is 1.24× that at κ = 3.5, 0.56× at κ = 7; their quoted accuracy 40%.)
- Results (nothing tuned; n_e0, R_high as the presets):

  | | thermal | κ, ε = 0 | κ, ε = 0.015 | κ, ε = 1 | observed |
  |---|---|---|---|---|---|
  | Sgr A* 230 GHz (angle-avg) | 3.36 Jy | 3.36 | 3.36 | 3.36 | 2.4 Jy (EHT 2022) |
  | Sgr A* 2.2 µm | 0.0089 mJy | 0.0089 | 0.0089 | 0.0089 | 1.1 ± 0.3 mJy median (GRAVITY 2020) |
  | Sgr A* 2–10 keV | 1.9×10³⁰ | 1.9×10³⁰ | 1.9×10³⁰ | 1.9×10³⁰ erg/s | |
  | M87* 230 GHz | 0.59 Jy | 0.46 | 0.46 | 0.57 | 0.5 Jy (EHT 2019) |
  | M87* 2.2 µm | 0.017 mJy | 0.54 | 0.54 | 0.67 mJy | |
  | M87* NIR α (F_ν ∝ ν^α, 1.65–3.8 µm) | | −1.69 | −1.69 | −1.75 | |
  | M87* 2–10 keV | 4.4×10³⁹ | 8.0×10³⁹ | 7.7×10³⁹ | 9.2×10³⁹ erg/s | ≲ 4×10⁴⁰ |

- Sgr A*: nothing changes. Its preset has no jet sheath, and its flow is weakly magnetised: σ = 0.003–0.1 (β ≥ 0.3), where
  Ball et al.'s fit gives κ = 11–28 (e.g. r = 5 M: κ 11 at 45°, 18 in the plane): steeper than the fits' κ ≤ 8, and below the
  PIC fit's own σ > 0.1. By the published rule those electrons stay thermal, so the NIR stays ~120× short of GRAVITY's median.
  In the published models the hard tails (κ ≈ 3–7) sit where σ ~ 0.1–5: the jet sheath (Davelaar et al. 2018/2019; Fromm et
  al. 2022, who find "the kappa eDF is mainly used in the jet sheath region"). For Sgr A* that needs a magnetised sheath or a
  MAD-like flow, which this preset doesn't have; adding one would be a model change, not this prescription. The NIR index
  printed (−0.30) is the thermal first-order Compton's.
- M87*: the sheath (σ ≈ 7/r: 0.5–3, β = 0.1) gets κ ≈ 6.7–7.7 out to ~15 M (beyond, κ > 8 and thermal); the flow stays thermal,
  so `all` and `jet` give the same. The NIR rises 33–40× (to 0.5–0.7 mJy, 97% synchrotron), with α ≈ −1.7: the steep
  κ ≈ 7 tail (asymptotically −(κ − 2)/2 ≈ −2.5, flattened by the mix and by absorption). 230 GHz falls 22% at ε ≤ 0.015 (w =
  (κ − 3)/κ Θ_e moves the thermal energy into the tail, so the core is cooler), and is back to −3% at ε = 1. The 2–10 keV
  rises ~2× (seed photons and κ electrons; seed-to-seed noise ±25%), still under the core's bound.
- GRAVITY 2020's spectral index: the paper itself quotes (from Gillessen et al. 2006) νF_ν ∝ ν^{+0.5} (F_ν ∝ ν^−0.5) for flares
  and νF_ν ∝ ν^−2 in the faint state. Neither run is comparable: Sgr A* has no κ electrons here, and M87*'s −1.7 is a
  different source.
- Uncertainties: Pandya's fits 35–40% (Stokes I, at their range's edges); Ball's fit used at the published papers' (and
  beyond its σ, β) range; the fluid β in place of the proton β; no cooling break (the tail's X-ray synchrotron is an upper
  limit); flat space and angle-averaged as before; the scattering rate thermal.
- (Merged. The M87* numbers above were run on the earlier preset, β₀ 10 and n_e0 2.4e6, before the MAD change; thermal
  `--sed` output is unchanged by the merge. 154 tests pass.)

## M87* (feature check): the 3-D fit at 500 px, and where the filled centre's light comes from
- `--beta0` now overrides the preset's β₀, as `--ne0` and `--rhigh` do; `BH_HOTRMIN` (diagnostics) drops the hot flow inside
  a radius.
- **Step 52's 3-D fit, re-measured** (β₀ 10, n_e0 2.6e6, R_high 160, 3-D gas at 12 orbits; 200 → 500 px): 0.505 → 0.505 Jy,
  ring 36.5 → 36.5 µas, f_c 0.57 → 1.15, net |m| 1.5%, ⟨|m|⟩ at 20 µas 7.3 → 6.8%, |β₂| 0.068 → 0.064. Its polarisation is
  inside the EHT's ranges and holds at 500 px; its ring is small (EHT 42 ± 3) and its centre brighter than its ring.
  The MAD preset (β₀ 1, no 3-D gas) is the reverse: ring 39.5–40.5 µas, polarisation far too low. Neither matches all.
- **The centre's light** (MAD preset, 500 px), dropping the flow inside r:
  | r cut | 0 | 3 M | 4 M | 6 M | 8 M |
  | flux (Jy) | 0.49 | 0.48 | 0.43 | 0.15 | 0.02 |
  | ring (µas) | 39.5 | 40.5 | 43.5 | 57.5 | 70.5 |
  | f_c | 0.57 | 0.54 | 0.47 | 0.30 | 0.14 |
  An empty ring of 57.5 µas would give f_c ≈ 0.03, of 70.5 µas ≈ 0. So the centre's light is not from the horizon's
  neighbourhood (inside 3 M) nor the jet (`--jet 0` gives the same): it is gas at r ≳ 4–8 M lying in front of the hole,
  between the funnel and the midplane, in a flow this thick (H/r = HOTH). Whether that is wrong needs the EHT's own GRMHD
  images measured the same way: their f_C < 0.1 is a model-fit quantity, not this blurred-image ratio.

## Performance (measurement): the radio view's options at full size, machine quiet
- M87* preset, 1788 × 1118, one sample a pixel, load average ~8–13: trace 20.6 ms (no polarisation), 24.3 ms (with),
  27.0 ms (with the 3-D gas's field and density too); shade 1.2–1.4 ms. With the 3-D gas's own 4 ms budget a frame, every
  radio option now fits the 33 ms of 30 fps. Polarisation costs 3.7 ms, the 3-D gas's lookups 2.7 ms; no change made.

## 3-D gas (feature check): a stronger starting vertical field doesn't give M87* the EHT's pattern
- Fix: the saved warmed-up ring is now keyed by `BH_THICKBETA` too (a ring started with another field is another ring;
  before, such a run silently loaded the default one).
- The thick ring started with net vertical flux at β = 1600 (default), 200 and 50, 12 orbits, M87* at step 52's settings,
  400 px, no saved state:
  | start β | flux | ring | ⟨|m|⟩ at 20 µas | net |m| | |β₂| | arg β₂ |
  | 1600 | 0.507 Jy | 37.5 µas | 6.7% | 1.4% | 0.062 | −27° |
  | 200  | 0.508 Jy | 37.5 µas | 9.2% | 1.1% | 0.087 | +32° |
  | 50   | 0.509 Jy | 37.5 µas | 10.4% | 0.8% | 0.101 | +20° |
  EHT 2017: 5.7–10.7%, 1–3.7%, 0.04–0.07, −163° to −129° (+129° to +163° mirrored).
- More flux makes the ring more ordered (|β₂| and ⟨|m|⟩ rise) but leaves the angle near 0°, 100°+ from the EHT's, and the
  ring and centre unchanged. A MAD's pattern comes from the flux threading the horizon (EHT 2021 paper VIII), and this ring
  ends at 6 M, a local patch with no horizon: net flux through it is not a MAD. Nothing changed (default stays 1600).

## Performance: κ absorption without the emissivity lookup
- `--sed --kappa` took twice the thermal time for M87* (pass 1: 43 s against 22 s, machine loaded, load average ~50).
  The absorption-only paths (pass 1's seed rays, `coeffs`) called `Kappa.coefficients` and threw its emissivity away;
  `Kappa.alpha` now gives ᾱ_ν alone (the same expression). Pass 1 43 → 41 s: within the noise. The rest of the doubling is
  the κ tail itself: it emits in many more frequency bins (to the infrared and X-rays), each traced, so it stays.

## Sgr A* (feature check): as a MAD; and a correction to the M87* jet check
- **Correction.** The "`--jet 0` and `--jet 1` match" lines above (the 500 px correction and the centre-light entry) came
  from a zsh loop that passed "--jet 0" as one argument, which the app ignored: both runs had the preset's jet. Redone:
  M87* (MAD preset, 500 px) without the jet wall 0.369 Jy, ring 40.5 µas, f_c 0.49; with it 0.49 Jy, 39.5 µas, 0.57. So
  the jet wall gives a quarter of the flux and some of the centre's light; the disc alone still fills it (empty ring: 0.29).
- **Sgr A* as a MAD** (EHT 2022 paper V also favours MAD): β₀ 1, n_e0 refitted to 1.85e6, 500 px: 2.48 Jy, ring 57.5 µas,
  f_c 0.11, net |m| 3.1%, ⟨|m|⟩ 25.3% (14.5% at 20 µas), |β₂| 0.102. The preset (β₀ 10, n_e0 1.9e7): 2.43 Jy, 54.5 µas,
  0.15, 2.2%, 28.4%, 0.073. EHT: ring 51.8 ± 2.3 µas; net |m| ≈ 5%, ⟨|m|⟩ ≈ 25% (2024 paper VII). The MAD's polarisation is
  as close or closer, its ring 2.5σ too big against the preset's 1.2σ: no clear gain, so the preset is unchanged.

## Presets: 3C 273, a real quasar; no 3-D gas for an empty hole
- "3C 273: a real quasar" (panel, Real black holes; `--3c273`): 2.6×10⁸ Suns and an inclination of ~12° from GRAVITY's
  resolved broad-line region (GRAVITY Collaboration 2018); the gas supply from its optical–UV luminosity, ~3×10⁴⁷ erg/s
  (Courvoisier & Camenzind 1989), as Ṁ = L/(η c²): 26 Suns a year, 4.5× Eddington's rate. Spin 0.9 assumed (a broad iron
  line hints at fast spin, Türler et al. 2006); no flux carried in, so no jet (3C 273's is not modelled). The physics then gives
  3.2× the Eddington limit (slim disc, light capped), 1.05×10⁴⁷ erg/s, M_B(AB, 4400 Å) −25.1, self-gravitating beyond 4834 M.
  Seen 12° from the axis, as from Earth, at 250 M: a face-on, blue-white disc; `shots/40-3c273.png`. Fly round it to see it edge-on.
- Gaia BH3 (nothing falling in) now turns the 3-D gas off: it was still being simulated (21.9 ms of GPU a frame) for a hole
  with no gas.
- Presets now reset what the source doesn't measure (thickness, edge, optical depth, flux, 3-D gas, overlays) to the defaults:
  after 3C 273, its 0.3-thick disc out to 1000 M carried over and buried Cyg X-1 and GRS 1915+105 in white. The thin-disc
  presets are seen from 120 M (was 30: the disc filled the frame) at exposure 0.5 (the auto-exposure meters on the frame, and a
  small disc against black sky burned white at 6); 3C 273 from 3000 M at 0.5. `shots/40-3c273.png`, `shots/41-disc-presets.png`.
