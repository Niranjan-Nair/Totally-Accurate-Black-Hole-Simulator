// Winds: a disc fed faster than its own light lets it shine blows the excess off. Inside the spherization radius, where the light
// the disc has given out would pass Eddington's limit, the light's pressure lifts gas off each ring at the rate that keeps it at the
// limit, so the gas reaching radius r is Ṁ₀ r / r_sph and the rest leaves as a wind (Shakura & Sunyaev 1973; Poutanen et al. 2007).
// That wind is ionised gas, and thick to electron scattering: its light gets out only from a photosphere far beyond r_sph, which hides the
// disc from every direction but down the empty funnel round the axis (Poutanen et al. 2007). Nothing here is told when a hole has a wind: below Eddington's rate r_sph lies inside the disc's inner edge and there is none.
// (A quasar's line-driven wind, which a disc below Eddington's rate can have, is thin to the continuum: it shows as absorption lines,
// which these pictures don't resolve.)
import Foundation

public enum Wind {
    static let c = 2.998e10, mSun = 1.989e33, year = 3.156e7, mP = 1.6726e-24, rgSunCm = 1.476625e5
    public static let sigmaT = 6.6524587e-25   // cm²

    /// Where the disc's light reaches Eddington's limit, M: the gas has given out ½ GMṀ/r (half its binding energy) by r, so
    /// r_sph = ½ Ṁc²/L_Edd (Shakura & Sunyaev 1973)
    public static func spherization(supply: Double, mSun m: Double) -> Double {
        0.5 * max(supply, 0) * mSun / year * c * c / Accretion.eddingtonLuminosity(mSun: m)
    }

    /// The share of the gas supplied that has been blown off inside r (M), for a disc from rIn: (r − r_in)/r_sph, all of it that will be
    /// by r_sph (what is left, r_in/r_sph, reaches the hole)
    public static func lost(_ r: Double, rIn: Double, rSph: Double) -> Double {
        guard rSph > rIn else { return 0 }

        return min(max(r - rIn, 0), rSph - rIn) / rSph
    }

    /// The wind's speed / c: about the escape speed where most of it is launched, √(2 r_g / r_sph) (radiation-driven winds leave at
    /// roughly the escape speed of where they start: Shakura & Sunyaev 1973; Poutanen et al. 2007)
    public static func speed(rSph: Double) -> Double { min((2 / max(rSph, 2)).squareRoot(), 0.9) }

    /// Polar angles it fills, as cosines of the angle from the axis: from the disc's surface (3 H above the midplane, H/R = hr) up to the
    /// empty funnel round the axis (35°: between the 30–40° simulations find; Sądowski & Narayan 2016)
    public static func band(hr: Double) -> (lo: Double, hi: Double) {
        let disc = 3 * hr / (1 + 9 * hr * hr).squareRoot()   // cos θ at z = 3H
        return (min(disc, 0.81), cos(35 * Double.pi / 180))
    }

    /// Electron density n_e = N₀ lost(r) / r² (cm⁻³, r in M): what has been blown off inside r, flowing out through the band's solid
    /// angle Ω at speed v, as ionised hydrogen (n_e = ρ / m_p): N₀ = Ṁ₀ / (Ω r_g² v m_p)
    public static func density0(supply: Double, mSun m: Double, rSph: Double, hr: Double) -> Double {
        let b = band(hr: hr), omega = 4 * Double.pi * max(b.hi - b.lo, 1e-3), rg = rgSunCm * m
        return max(supply, 0) * mSun / year / (omega * rg * rg * speed(rSph: rSph) * c * mP)
    }

    /// Where it turns transparent, M, and how hot it looks there, K: beyond r_sph the depth falls as 1/r, so τ = 1 at r_ph = τ(r_sph) r_sph,
    /// and the disc's light L comes out through it as a black body of L / 4π r_ph² σ (as Poutanen et al. 2007; τ(r_sph) ∝ ṁ^½ and
    /// r_sph ∝ ṁ make r_ph ∝ ṁ^{3/2}, their scaling). nil with no wind, or one thin to its light.
    public static func photosphere(supply: Double, mSun m: Double, rIn: Double, hr: Double, luminosity L: Double) -> (r: Double, T: Double)? {
        let tau = depth(supply: supply, mSun: m, rIn: rIn, hr: hr)

        guard tau > 1 else { return nil }

        let r = tau * spherization(supply: supply, mSun: m), R = r * rgSunCm * m
        return (r, pow(L / (4 * Double.pi * R * R * 5.6704e-5), 0.25))
    }

    /// Its Thomson depth outward from r_sph, along the band
    public static func depth(supply: Double, mSun m: Double, rIn: Double, hr: Double) -> Double {
        let rs = spherization(supply: supply, mSun: m)

        guard rs > rIn else { return 0 }

        return density0(supply: supply, mSun: m, rSph: rs, hr: hr) * lost(rs, rIn: rIn, rSph: rs) * sigmaT * rgSunCm * m / rs
    }
}
