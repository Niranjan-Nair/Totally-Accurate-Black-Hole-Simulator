// Ported from src/spectrum.rs.
import Foundation

/// Blackbody colour: Planck's law integrated against the CIE 1931 2° observer.
///
/// The colour-matching functions are the multi-lobe Gaussian fit of
/// Wyman, Sloan & Shirley 2013 (JCGT 2(2), "Simple Analytic Approximations to the
/// CIE XYZ Color Matching Functions"). Because I_ν/ν³ is Lorentz invariant, a
/// blackbody of temperature T seen with frequency ratio g = ν_obs/ν_emit is
/// exactly a blackbody of temperature gT, so one table indexed by temperature
/// gives both the Doppler/gravitational colour shift and the full beaming of the
/// visible-band brightness (not just the bolometric g⁴).
public enum Spectrum {
    public static let tMin: Double = 300.0
    public static let tMax: Double = 1.0e6
    public static let lutN: Int = 1024

    static func lobe(_ l: Double, _ mu: Double, _ s1: Double, _ s2: Double) -> Double {
        let t = (l - mu) / (l < mu ? s1 : s2)
        return exp(-0.5 * t * t)
    }

    static func cmf(_ nm: Double) -> SIMD3<Double> {
        let x = 1.056 * lobe(nm, 599.8, 37.9, 31.0) + 0.362 * lobe(nm, 442.0, 16.0, 26.7) - 0.065 * lobe(nm, 501.1, 20.4, 26.2)
        let y = 0.821 * lobe(nm, 568.8, 46.9, 40.5) + 0.286 * lobe(nm, 530.9, 16.3, 31.1)
        let z = 1.217 * lobe(nm, 437.0, 11.8, 36.0) + 0.681 * lobe(nm, 459.0, 26.0, 13.8)
        return SIMD3(x, y, z)
    }

    /// Linear Rec.709 radiance of a blackbody: returns (chromaticity with luminance 1, ln luminance).
    public static func blackbody(_ t: Double) -> (rgb: SIMD3<Double>, lnY: Double) {
        let H = 6.626_070_15e-34
        let C = 2.997_924_58e8
        let KB = 1.380_649e-23
        var xyz = SIMD3<Double>(repeating: 0)
        var nm: Double = 360.0
        while nm <= 830.0 {
            let l = nm * 1e-9
            let b = 2.0 * H * C * C / pow(l, 5) / (exp(H * C / (l * KB * t)) - 1.0)
            xyz += b * cmf(nm) * 1e-9
            nm += 1.0
        }
        var rgb = SIMD3<Double>(
            3.2406 * xyz[0] - 1.5372 * xyz[1] - 0.4986 * xyz[2],
            -0.9689 * xyz[0] + 1.8758 * xyz[1] + 0.0415 * xyz[2],
            0.0557 * xyz[0] - 0.2040 * xyz[1] + 1.0570 * xyz[2])
        let y = xyz[1]
        // Out-of-gamut (very red) colours: desaturate towards grey at constant luminance.
        let lo = min(rgb[0], rgb[1], rgb[2])
        if lo < 0.0 {
            let k = y / (y - lo)
            for i in 0..<3 { rgb[i] = y + (rgb[i] - y) * k }
        }
        return (rgb / y, log(y))
    }

    /// Colour temperature from a linear-sRGB colour's blue-to-red ratio, as a table of
    /// ln T at CT_N evenly spaced x = ln(b / r) from CT_X0 to CT_X1, built by inverting
    /// the blackbody colours (b / r rises steadily with T). Used per texel of the Milky
    /// Way so each part of it is Doppler-shifted as a blackbody of its own colour.
    /// Below ~2,500 K the sRGB colour is out of gamut and desaturated, so redder texels
    /// read as the table's first entry.
    public static let ctN: Int = 64

    /// The colour-temperature table: `lnT` holds `ctN` values of ln T at x = ln(b / r)
    /// evenly spaced from `x0` to `x1` (the shader's `uCT[64]` and `uCTx`).
    public struct ColourTemperatureTable {
        public var x0: Double
        public var x1: Double
        public var lnT: [Double]
        public init(x0: Double, x1: Double, lnT: [Double]) { self.x0 = x0; self.x1 = x1; self.lnT = lnT }
        /// `lnT` as single precision, for upload as the `uCT` uniform array.
        public var lnTFloat: [Float] { lnT.map { Float($0) } }
    }

    public static func colourTemperatureTable() -> ColourTemperatureTable {
        let xOf = { (t: Double) -> Double in
            let c = blackbody(t).rgb
            return log(c[2] / c[0])
        }
        let (t0, t1) = (2500.0, 40000.0)
        let (x0, x1) = (xOf(t0), xOf(t1))
        let table = (0..<ctN).map { i -> Double in
            let x = x0 + (x1 - x0) * Double(i) / Double(ctN - 1)
            // Bisection in ln T.
            var (lo, hi) = (log(t0), log(t1))
            for _ in 0..<60 {
                let mid = 0.5 * (lo + hi)
                if xOf(exp(mid)) < x { lo = mid } else { hi = mid }
            }
            return 0.5 * (lo + hi)
        }
        return ColourTemperatureTable(x0: x0, x1: x1, lnT: table)
    }

    public static func colourTemperature(_ rgb: SIMD3<Double>, _ tab: ColourTemperatureTable) -> Double {
        let (x0, x1, t) = (tab.x0, tab.x1, tab.lnT)
        let x = log(max(rgb[2], 1e-6) / max(rgb[0], 1e-6))
        let f = min(max((x - x0) / (x1 - x0), 0.0), 1.0) * Double(ctN - 1)
        let i = min(Int(f), ctN - 2)
        return exp(t[i] + (t[i + 1] - t[i]) * (f - Double(i)))
    }

    public static func lnLuminance(_ t: Double) -> Double {
        blackbody(t).lnY
    }

    /// RGBA table over log-spaced temperature: rgb = chromaticity, a = ln luminance.
    public static func blackbodyLUT() -> [Float] {
        var out = [Float]()
        out.reserveCapacity(lutN * 4)
        for i in 0..<lutN {
            let t = tMin * pow(tMax / tMin, Double(i) / Double(lutN - 1))
            let (c, lnY) = blackbody(t)
            out.append(contentsOf: [Float(c[0]), Float(c[1]), Float(c[2]), Float(lnY)])
        }
        return out
    }

    /// Effective temperature from B-V colour index (Ballesteros 2012, EPL 97, 34008).
    public static func bvToKelvin(_ bv: Double) -> Double {
        let bv = min(max(bv, -0.4), 2.0)
        return 4600.0 * (1.0 / (0.92 * bv + 1.7) + 1.0 / (0.92 * bv + 0.62))
    }

    /// Colour-correction factor f = T_colour / T_eff of a disk atmosphere, as fitted to
    /// radiative-transfer models by Done et al. 2012 (eq. 1; after Davis et al. 2005):
    /// 1 below 3 × 10⁴ K, where hydrogen is not ionised and absorption keeps the
    /// spectrum thermal; (T/3 × 10⁴ K)^0.82 up to 10⁵ K; and (72 keV / kT)^{1/9} above,
    /// where electron scattering dominates. The two upper branches meet within 2%.
    public static func colourCorrection(_ tEff: Double) -> Double {
        let KEV_PER_K = 8.617_333e-8
        if tEff < 3.0e4 {
            return 1.0
        } else if tEff < 1.0e5 {
            return pow(tEff / 3.0e4, 0.82)
        } else {
            return pow(72.0 / (tEff * KEV_PER_K), 1.0 / 9.0)
        }
    }
}
