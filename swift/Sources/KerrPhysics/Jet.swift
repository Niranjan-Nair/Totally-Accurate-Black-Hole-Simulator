// Jets: what a spinning hole does with the magnetic flux the gas brings it. Field lines threading the horizon are wound up by the
// hole's spin and carry its rotational energy away (Blandford & Znajek 1977). Nothing here is told which holes have jets: a hole
// with no spin, or no flux on it, has none, and how strong one is follows from the spin and the flux.
import Foundation

public enum Jet {
    static let c = 2.998e10, mSun = 1.989e33, year = 3.156e7, rgSunCm = 1.476625e5

    /// The most flux a hole can hold, as φ = Φ_BH / √(Ṁ r_g² c) (Gaussian units): past it, the field's pressure pushes the gas back
    /// and the extra flux is shed (magnetically arrested discs; φ ≈ 47 on average in Tchekhovskoy, Narayan & McKinney 2011).
    public static let madFlux = 47.0

    /// Blandford–Znajek's constant for the shape of the field: 1/6π ≈ 0.053 for a split monopole, 0.044 for a paraboloid; ≈ 0.05 in
    /// the simulations' jets (Tchekhovskoy, Narayan & McKinney 2010)
    public static let kappa = 0.05

    /// Jet power over Ṁc² for flux φ on a hole of spin a, charge q:
    /// η = (κ/4π) φ² Ω_H² f(Ω_H), f = 1 + 1.38 Ω_H² − 9.2 Ω_H⁴ (Tchekhovskoy, Narayan & McKinney 2010, eq. 9; good to spins of 0.99),
    /// Ω_H in c/r_g. A magnetically arrested disc round a hole of a = 0.99 gives ~140% (Tchekhovskoy et al. 2011): more power out
    /// than the gas brings in, the rest taken from the hole's spin.
    public static func efficiency(a: Double, q: Double = 0, flux: Double) -> Double {
        let phi = min(max(flux, 0), madFlux), om = Kerr.horizonOmega(a: a, q: q), o2 = om * om
        return kappa / (4 * .pi) * phi * phi * o2 * max(1 + 1.38 * o2 - 9.2 * o2 * o2, 0)
    }

    /// Turbulent magnetic Prandtl number, viscosity over resistivity: of order 1 in MHD turbulence (Guan & Gammie 2009; Lesur &
    /// Longaretti 2009)
    public static let prandtl = 1.0

    /// How much of the flux the gas carries reaches the hole, as φ like `madFlux`. A thin, turbulent disc drags field lines in at
    /// v_r ≈ α (H/R)² v_K while they slip back out through its resistivity η = α H² Ω / Pm, so they bend in only by
    /// B_r/B_z ≈ v_r H / η = Pm H/R, and a thin disc brings in about that fraction of the flux it is given (Lubow, Papaloizou &
    /// Pringle 1994). A thick, hot flow (H/R ~ 1) brings in all of it (Narayan, Igumenshchev & Abramowicz 2003), until the hole is
    /// arrested. `thinHR`: the thin disc's H/R at its inner edge, if a thin disc reaches the hole; nil for a hot flow.
    public static func holeFlux(carried: Double, thinHR: Double?) -> Double {
        let carry = thinHR.map { min(prandtl * max($0, 0), 1) } ?? 1
        return min(max(carried, 0) * carry, madFlux)
    }

    /// Both jets' power, erg s⁻¹, when `supply` M☉ yr⁻¹ reaches the hole
    public static func power(supply: Double, a: Double, q: Double = 0, flux: Double) -> Double {
        efficiency(a: a, q: q, flux: flux) * supply * mSun / year * c * c
    }

    // ── the jet's body ──
    /// Cylindrical radius of the jet's wall at height z (M): a paraboloid anchored on the horizon (rH: its radius), as the funnel of
    /// the simulations and M87's jet near its base (z ∝ R^1.7: Asada & Nakamura 2012). The radio view's sheath uses the same.
    public static func wall(z: Double, rH: Double) -> Double { 1.6 * rH * (1 + abs(z) / rH).squareRoot() }

    /// Field lines turn at half the horizon's rate, which draws the most power from it (Blandford & Znajek 1977)
    public static func fieldOmega(a: Double, q: Double = 0) -> Double { 0.5 * Kerr.horizonOmega(a: a, q: q) }

    /// Most Lorentz factor the flow reaches: set by how much energy each unit of mass carries, which the launching doesn't fix;
    /// ~10 is typical of the fast jets VLBI follows (Lister et al. 2009, MOJAVE)
    public static let gammaMax = 10.0

    /// Bulk Lorentz factor at cylindrical radius R (M): a collimating, magnetically driven flow speeds up as Γ ≈ Ω_F R / c past the
    /// light cylinder (Komissarov et al. 2007; Tchekhovskoy, McKinney & Narayan 2009), until its field's energy is spent
    public static func lorentz(R: Double, omegaF: Double) -> Double { min((1 + omegaF * omegaF * R * R).squareRoot(), gammaMax) }

    // ── its light ──
    /// Share of the jet's power it radiates: ~10% (Ghisellini et al. 2014, from blazars' spectra against their jets' power)
    public static let radiated = 0.1

    /// Where it radiates: dissipation spread evenly in ln z from near the base out to the "blazar zone", ~10³ Schwarzschild radii
    /// (Ghisellini & Tavecchio 2009), M
    public static let zFrom = 10.0, zTo = 1e4

    /// Electrons accelerated by reconnection in a magnetically dominated flow come out as N(γ) ∝ γ^−p, p ≈ 2 at σ ~ 10 (Sironi &
    /// Spitkovsky 2014); in fields this strong they cool at once, so the synchrotron spectrum is L_ν ∝ ν^−p/2 = ν^−1, flat in νL_ν,
    /// from the electrons' gyro-frequency up to the most a radiation-limited accelerator can give, ~160 MeV (Guilbert, Fabian & Rees
    /// 1983; de Jager et al. 1996): 3.9×10²² Hz, both in the flow's frame
    public static let nuTop = 3.9e22

    /// Comoving field, G, at height z (M), from the power one jet carries as Poynting flux: P/2 = (c/4) B_lab² R², B' = B_lab/Γ
    public static func field(power: Double, z: Double, rH: Double, omegaF: Double, mSun m: Double) -> Double {
        let R = wall(z: z, rH: rH), rcm = R * rgSunCm * m
        return (2 * power / (c * rcm * rcm)).squareRoot() / lorentz(R: R, omegaF: omegaF)
    }

    /// ln(ν_top / ν_low): the spectrum's span, with ν_low the gyro-frequency 2.8 MHz/G × B' (taken at 100 M: it only enters as a log)
    public static func spectralSpan(power: Double, rH: Double, omegaF: Double, mSun m: Double) -> Double {
        let b = field(power: power, z: 100, rH: rH, omegaF: omegaF, mSun: m)
        return log(nuTop / max(2.8e6 * b, 1))
    }

    // ── at radio frequencies ──
    // Cooled at once, electrons injected as γ^−2 pile up as N(γ) = K γ^−3 (each γ holds what passed through it), which gives the
    // L_ν ∝ ν^−1 above. The same electrons absorb: synchrotron self-absorption (Rybicki & Lightman 1979, eqs. 6.36 and 6.53, with
    // pitch angles averaged), so where the jet is compact and its field strong it is opaque at radio frequencies, as quasars' radio
    // cores are, and shows the electrons' own temperature instead.
    public static let electronIndex = 3.0
    static let e = 4.8032e-10, me = 9.1094e-28, kB = 1.380649e-16

    /// j_ν = cj K B² ν^−1 (erg s⁻¹ cm⁻³ Hz⁻¹ sr⁻¹; K in cm⁻³, B in G), for N(γ) = K γ^−3
    public static var cj: Double {
        let s = electronIndex, avg = pitchAverage((s - 1) / 2 + 1)
        return 3.0.squareRoot() * e * e * e / (4 * .pi * me * c * c * (s + 1)) * tgamma(s / 4 + 19.0 / 12) * tgamma(s / 4 - 1.0 / 12)
            * pow(2 * .pi * me * c / (3 * e), -(s - 1) / 2) * avg
    }

    /// α_ν = ca K B^2.5 ν^−3.5 (cm⁻¹), the same electrons (N(E) = K (m c²)^(s−1) E^−s in R&L's form)
    public static var ca: Double {
        let s = electronIndex, avg = pitchAverage((s + 2) / 2)
        return 3.0.squareRoot() * e * e * e / (8 * .pi * me) * pow(3 * e / (2 * .pi * pow(me, 3) * pow(c, 5)), s / 2) * pow(me * c * c, s - 1)
            * tgamma((3 * s + 2) / 12) * tgamma((3 * s + 22) / 12) * avg
    }

    /// ⟨sin^q α⟩ over an isotropic distribution of pitch angles: √π Γ(q/2 + 1) / (2 Γ(q/2 + 3/2))
    static func pitchAverage(_ q: Double) -> Double { Double.pi.squareRoot() * tgamma(q / 2 + 1) / (2 * tgamma(q / 2 + 1.5)) }

    /// For the renderer's radio view: ln of (radiated P / (2 ln(zTo/zFrom) π · 4π ln(ν_top/ν_low))), so that in the flow's frame
    /// j'_ν = e^that / (z R² Γ ν') with z, R in cm; and ln(2P/c), so that B' = √(e^that) / (R Γ)
    public static func radioScales(power: Double, rH: Double, omegaF: Double, mSun m: Double) -> (lnJ: Double, lnB: Double) {
        guard power > 0 else { return (-1e9, -1e9) }

        let span = spectralSpan(power: power, rH: rH, omegaF: omegaF, mSun: m)
        return (log(radiated * power / (2 * log(zTo / zFrom) * .pi * 4 * .pi * span)), log(2 * power / c))
    }

    /// The jets' light, for the renderer: a jet radiates `radiated` of its power, a dz/(z ln(zTo/zFrom)) share of it between z and
    /// z + dz, spread evenly over its width, isotropically in its own frame with L'_ν ∝ ν^−1. The specific intensity a ray picks up
    /// over ds (M) at a point where the flow has Lorentz factor Γ and the light is shifted by g = ν_seen/ν_sent, at wavelength λ, is
    ///   I_λ = k g³ ds / (z R² Γ λ),   k = radiated P / (8π² ln(zTo/zFrom) ln(ν_top/ν_low) r_g²)   (cgs, λ in cm)
    /// (the comoving emissivity is the lab-frame power per volume over 4πΓ; j_ν/ν² is invariant, so with L'_ν ∝ ν^−1 the jet keeps
    /// its colour and its brightness goes as g³). Returns k.
    public static func intensityScale(power: Double, rH: Double, omegaF: Double, mSun m: Double) -> Double {
        guard power > 0 else { return 0 }

        let rg = rgSunCm * m
        return radiated * power / (8 * .pi * .pi * log(zTo / zFrom) * spectralSpan(power: power, rH: rH, omegaF: omegaF, mSun: m) * rg * rg)
    }
}
