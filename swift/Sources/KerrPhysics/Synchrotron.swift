// Ported from ../src/synchrotron.rs, with the hole's charge q (Kerr–Newman) where the spacetime enters.
import Foundation

/// Hot accretion flow ("RIAF") emission: thermal synchrotron from two-temperature
/// plasma, in cgs units. The fragment shader (`hot()` in trace.frag) carries the same
/// formulas; these are the reference and the tests.
///
/// The holes the Event Horizon Telescope has imaged are fed slowly by hot, thin,
/// magnetised gas (Narayan & Yi 1995; Yuan & Narayan 2014). The plasma model is
/// analytic, in the spirit of Yuan, Quataert & Narayan 2003 and Broderick et al. 2016:
/// density n ∝ r^-1.1 with a Gaussian vertical profile of thickness H/r, protons near
/// the virial temperature θ_p = kT_p/(m_p c²) = (H/r)²/r, a magnetic field from the
/// plasma beta, and electrons cooler than the protons by the R(β) prescription of
/// Mościbrodzka, Falcke & Shiokawa 2016, which the EHT uses to interpret its images.
///
/// The plasma model itself is Newtonian in form and does not see the charge; the
/// spacetime enters through the horizon (the jet funnel's anchor) and the jet power.
public enum Synchrotron {
    /// Electron charge, esu.
    public static let e: Double = 4.803_204_7e-10
    public static let c: Double = 2.997_924_58e10
    public static let me: Double = 9.109_383_7e-28
    public static let mp: Double = 1.672_621_9e-24
    public static let kb: Double = 1.380_649e-16
    public static let h: Double = 6.626_070_15e-27

    /// Gravitational radius GM/c² of one solar mass, cm.
    public static let rgSun: Double = 1.476_625e5

    /// Modified Bessel function K₂(x) = K₀(x) + 2K₁(x)/x, with the polynomial
    /// approximations of Abramowitz & Stegun 9.8.1–9.8.8 (relative error ≲ 10⁻⁶).
    /// trace.frag carries the same code.
    public static func k2(_ x: Double) -> Double {
        let k0: Double
        let k1: Double

        if x <= 2.0 {
            let t = (x / 3.75) * (x / 3.75)
            let i0 = 1.0 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * (0.0360768 + t * 0.0045813)))))
            let i1 = x * (0.5 + t * (0.87890594 + t * (0.51498869 + t * (0.15084934 + t * (0.02658733 + t * (0.00301532 + t * 0.00032411))))))
            let y = x * x / 4.0

            k0 = -log(x / 2.0) * i0 + (-0.57721566 + y * (0.42278420 + y * (0.23069756 + y * (0.03488590 + y * (0.00262698 + y * (0.00010750 + y * 0.0000074))))))
            k1 = log(x / 2.0) * i1 + (1.0 / x) * (1.0 + y * (0.15443144 + y * (-0.67278579 + y * (-0.18156897 + y * (-0.01919402 + y * (-0.00110404 + y * (-0.00004686)))))))
        } else {
            let y = 2.0 / x
            let ex = exp(-x) / x.squareRoot()

            k0 = ex * (1.25331414 + y * (-0.07832358 + y * (0.02189568 + y * (-0.01062446 + y * (0.00587872 + y * (-0.00251540 + y * 0.00053208))))))
            k1 = ex * (1.25331414 + y * (0.23498619 + y * (-0.03655620 + y * (0.01504268 + y * (-0.00780353 + y * (0.00325614 + y * (-0.00068245)))))))
        }

        return k0 + 2.0 * k1 / x
    }

    /// Angle-averaged thermal synchrotron emissivity j_ν (erg s⁻¹ cm⁻³ Hz⁻¹ sr⁻¹) of
    /// electrons of density `n` (cm⁻³) and temperature Θ_e = kT_e/(m_e c²) in a field `b`
    /// (G), by the fit of Mahadevan, Narayan & Yi 1996 (ApJ 465, 327):
    ///   j_ν = n e² ν / (√3 c K₂(1/Θ)) M(x),  x = 2ν / (3 ν_c Θ²),  ν_c = eB/(2π m_e c),
    ///   M(x) = 4.0505 x^-1/6 (1 + 0.40 x^-1/4 + 0.5316 x^-1/2) exp(−1.8899 x^1/3),
    /// per steradian (MNY's ε_ν = 4π j_ν). Checked against the exact integral in the tests.
    public static func jNu(n: Double, b: Double, theta: Double, nu: Double) -> Double {
        let nuc = e * b / (2.0 * Double.pi * me * c)
        let x = 2.0 * nu / (3.0 * nuc * theta * theta)
        let m = 4.0505 / pow(x, 1.0 / 6.0) * (1.0 + 0.40 / pow(x, 0.25) + 0.5316 / x.squareRoot()) * exp(-1.8899 * cbrt(x))

        return n * e * e * nu / (3.0.squareRoot() * c * k2(1.0 / theta)) * m
    }

    /// Planck B_ν(T).
    public static func planck(nu: Double, t: Double) -> Double {
        2.0 * h * nu * nu * nu / (c * c) / expm1(h * nu / (kb * t))
    }

    /// Absorption coefficient α_ν = j_ν / B_ν(T_e) (cm⁻¹), Kirchhoff's law.
    public static func alphaNu(n: Double, b: Double, theta: Double, nu: Double) -> Double {
        jNu(n: n, b: b, theta: theta, nu: nu) / planck(nu: nu, t: theta * me * c * c / kb)
    }

    /// Proton-to-electron temperature ratio R(β) = (R_high β² + R_low)/(1 + β²)
    /// (Mościbrodzka, Falcke & Shiokawa 2016): electrons are nearly as hot as the
    /// protons where the field dominates (β ≪ 1: jet, funnel) and much cooler in the
    /// gas-dominated disk (β ≫ 1).
    public static func rBeta(_ beta: Double, rHigh: Double, rLow: Double) -> Double {
        (rHigh * beta * beta + rLow) / (1.0 + beta * beta)
    }

    /// Blandford–Znajek jet power in units of its value at a = 1 (q = 0) for the same
    /// flux, ∝ Ω_H² (Tchekhovskoy, Narayan & McKinney 2010, leading order), with the
    /// horizon's angular velocity Ω_H = a / (r₊² + a²) (Kerr: a / (2 r₊); Kerr–Newman:
    /// r₊² + a² = 2r₊ − q²). It vanishes without spin: a jet needs a spinning hole to drive it.
    public static func bzPower(a: Double, q: Double = 0) -> Double {
        let om = Kerr.horizonOmega(a: a, q: q)
        return (om / 0.5) * (om / 0.5)
    }

    /// Plasma at Kerr–Schild radius r, height z (both in M) for the analytic flow.
    public struct Plasma: Sendable {
        /// Electron density, cm⁻³.
        public var n: Double

        /// Field strength, G.
        public var b: Double

        /// Electron temperature Θ_e = kT_e/(m_e c²).
        public var thetaE: Double

        public init(n: Double, b: Double, thetaE: Double) { (self.n, self.b, self.thetaE) = (n, b, thetaE) }
    }

    public struct Flow: Sendable {
        /// Density at r = 1 M in the midplane, cm⁻³.
        public var n0: Double

        /// Thickness H/r.
        public var h: Double

        /// Plasma beta in the midplane.
        public var beta0: Double
        public var rHigh: Double
        public var rLow: Double

        /// Horizon radius (sets the jet funnel).
        public var rh: Double

        public init(n0: Double, h: Double, beta0: Double, rHigh: Double, rLow: Double, rh: Double) {
            (self.n0, self.h, self.beta0, self.rHigh, self.rLow, self.rh) = (n0, h, beta0, rHigh, rLow, rh)
        }

        /// The same with the funnel anchored on the horizon of a hole of spin a and charge q,
        /// r₊ = 1 + √(1 − a² − q²).
        public init(n0: Double, h: Double, beta0: Double, rHigh: Double, rLow: Double, a: Double, q: Double = 0) {
            self.init(n0: n0, h: h, beta0: beta0, rHigh: rHigh, rLow: rLow, rh: Kerr.horizon(a: a, q: q))
        }

        public func plasma(r: Double, z: Double) -> Plasma {
            let s = z / (h * r)

            // The funnel inside the jet wall is nearly empty (in GRMHD it is magnetically
            // dominated and kept at the density floor).
            let rc = fmax(r * r - z * z, 0.0).squareRoot()
            let w = Synchrotron.funnelWall(z: z, rh: rh)
            let n = n0 * pow(r, -1.1) * exp(-0.5 * s * s) * Synchrotron.smoothstep(0.8 * w, 1.2 * w, rc)

            // Above the disk the field gains on the gas: β falls with height, to below 1
            // in the corona (0.3 here; GRMHD coronae and funnel walls reach 0.1–1).
            let beta = fmax(beta0 * exp(-s * s), fmin(0.3, beta0))
            let thetaP = h * h / r
            let rr = Synchrotron.rBeta(beta, rHigh: rHigh, rLow: rLow)
            let thetaE = thetaP * (Synchrotron.mp / Synchrotron.me) / rr

            // Magnetic pressure B²/8π = n k (T_p + T_e) / β.
            let b = (8.0 * Double.pi * n * Synchrotron.mp * Synchrotron.c * Synchrotron.c * thetaP * (1.0 + 1.0 / rr) / beta).squareRoot()

            return Plasma(n: n, b: b, thetaE: thetaE)
        }
    }

    /// Cylindrical radius of the jet funnel's wall at height z: a parabola anchored on
    /// the horizon, R = 1.6 r_H √(1 + |z|/r_H), roughly the shape of the
    /// Blandford–Znajek field lines in GRMHD (Tchekhovskoy, Narayan & McKinney 2010).
    public static func funnelWall(z: Double, rh: Double) -> Double {
        1.6 * rh * (1.0 + abs(z) / rh).squareRoot()
    }

    static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }
}
