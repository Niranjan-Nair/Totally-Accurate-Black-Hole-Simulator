// Ported from src/display.rs.
import Foundation

/// The display chain's physical pieces: glare as the eye scatters it, in visual
/// angle, independent of the field of view and the window's size.
public enum Display {
    /// The CIE 135/1999 general glare equation for a young eye (age 25, average
    /// pigmentation p = 0.5) without its age factor, which is 1.0 at that age to
    /// within 0.04%: equivalent veiling luminance per unit illuminance at the eye,
    /// in sr⁻¹, at `theta` degrees from a point source (valid from 0.1° to 100°).
    /// Vos & van den Berg 1999, CIE 135/1-6.
    public static func ciePSF(_ theta: Double) -> Double {
        let p = 0.5
        return 10.0 / (theta * theta * theta) + 5.0 / (theta * theta) + 0.1 * p / theta + 0.0025 * p
    }

    /// Fraction of a point's light the eye scatters to between `lo` and `hi`
    /// degrees from it: ∫ PSF dΩ, with dΩ = 2π θ dθ in steradians.
    public static func scatteredBetween(_ lo: Double, _ hi: Double) -> Double {
        let (lo, hi) = (max(lo, 0.1), min(hi, 100.0))

        if hi <= lo {
            return 0.0
        }

        let p = 0.5
        let deg = Double.pi / 180.0
        let k = 2.0 * Double.pi * (deg * deg)

        // Antiderivative of PSF(θ) θ.
        let prim = { (t: Double) -> Double in -10.0 / t + 5.0 * log(t) + 0.1 * p * t + 0.0025 * p * t * t / 2.0 }

        return k * (prim(hi) - prim(lo))
    }

    /// Blur radius, in full-resolution pixels, of level k of the glare pyramid
    /// (level 0 is half resolution): the 13-tap downsample and the tent upsample
    /// spread a texel over about 1.5 of its own width.
    public static func levelRadiusPx(_ k: Int) -> Double {
        1.5 * pow(2.0, Double(k + 1))
    }

    /// Most levels the pyramid ever has.
    public static let maxLevels: Int = 10

    /// Levels needed for the widest to reach 15° (at least 7, at most MAX_LEVELS):
    /// beyond that the eye's scatter is a near-uniform veil over any view.
    public static func levelsFor(_ pixelDeg: Double) -> Int {
        let n = (0..<maxLevels).first { levelRadiusPx($0) * pixelDeg >= 15.0 }.map { $0 + 1 } ?? maxLevels
        return max(n, 7)
    }

    /// How much light each level of the glare pyramid carries, as fractions of the
    /// total: level k stands for the octave of angles [r_k / 2, r_k], with r_k its
    /// blur radius in degrees (`pixelDeg` per full-resolution pixel); the widest
    /// level also takes the rest of the eye's scatter out to 30°, and the narrowest
    /// all of it from 0.1° (the bright core, which a coarse view cannot resolve).
    public static func glareWeights(_ pixelDeg: Double, levels: Int) -> [Double] {
        (0..<levels).map { k in
            let r = levelRadiusPx(k) * pixelDeg
            let lo = k == 0 ? 0.1 : 0.5 * r
            let hi = k + 1 == levels ? max(r, 30.0) : r

            return scatteredBetween(lo, hi)
        }
    }
}
