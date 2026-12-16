import Foundation

/// Polarised synchrotron light through hot electrons: what they emit, absorb and turn (Dexter 2016, MNRAS 462, 115, appendices A and B),
/// and the four Stokes parameters carried through a stretch of them. As `synchrotron` and `through` in 08-trace-gas.metal.
public enum StokesTransfer {
    /// Per length: absorption α_I, α_Q, α_V and rotation ρ_Q (conversion), ρ_V, with Q along the light's own E-vector
    public struct Coefficients {
        public var aI, aQ, aV, rQ, rV: Double

        public init(aI: Double, aQ: Double, aV: Double, rQ: Double, rV: Double) {
            (self.aI, self.aQ, self.aV, self.rQ, self.rV) = (aI, aQ, aV, rQ, rV)
        }
    }

    /// One stretch, `length` long, the same all through, whose black body is S: the light after it, for the light before it. I ± Q fade by
    /// α_I ± α_Q; then Q and U turn by ρ_V, then U and V by ρ_Q. Exact with either alone; with both, to second order in the stretch
    public static func through(_ before: SIMD4<Double>, _ c: Coefficients, source S: Double, length: Double) -> SIMD4<Double> {
        let tI = c.aI * length, tQ = c.aQ * length, tr = c.rV * length, tq = c.rQ * length, p = exp(-(tI + tQ)), m = exp(-(tI - tQ)), both = exp(-tI)
        var (i, q, u, v) = (before.x, before.y, before.z, before.w)

        // the light from behind
        (u, v) = ((cos(tq) * u - sin(tq) * v) * both, (sin(tq) * u + cos(tq) * v) * both)
        (q, u) = (cos(tr) * q - sin(tr) * u, sin(tr) * q + cos(tr) * u)
        (i, q) = (0.5 * ((i + q) * p + (i - q) * m), 0.5 * ((i + q) * p - (i - q) * m))

        // and its own: each of I ± Q its share of the black body; Q turned, and washed out, by the gas in front of it
        guard tI > 0 else { return SIMD4(i, q, u, v) }

        let lost = -expm1(-tI), ep = -expm1(-(tI + tQ)), em = -expm1(-(tI - tQ)), z = tI * tI + tr * tr
        let re = 1 - both * cos(tr), im = both * sin(tr), own = 0.5 * S * (ep - em), f = tI / lost / z

        return SIMD4(i + 0.5 * S * (ep + em), q + own * f * (re * tI + im * tr), u + own * f * (re * tr - im * tI), v + S * c.aV / c.aI * lost)
    }

    /// Of thermal electrons at Θ = kT/mc², n cm⁻³, in a field of B gauss at an angle of cosine `cosB` to the light, at ν Hz where they are at rest; per cm
    public static func thermal(n: Double, B: Double, theta: Double, nu: Double, cosB: Double) -> Coefficients {
        let e = 4.803_204_7e-10, me = 9.109_383_7e-28, cc = 2.997_924_58e10
        let sinB = max(1 - cosB * cosB, 1e-6).squareRoot(), nuB = e * B / (2 * .pi * me * cc), x = nu / (1.5 * nuB * sinB * theta * theta), k2 = Synchrotron.k2(1 / theta)
        let (k0, k1) = k01(1 / theta), y = pow(x, -1.0 / 3), base = n * e * e * cc / (2 * 3.0.squareRoot() * nu) * (2 / k2) * exp(-1.8899 / y) / (2 * theta * me * cc * cc)
        let X = 1 / (1.5 / 2.0.squareRoot() * 1e-3 * x).squareRoot(), c = n * e * e / (me * cc)
        var f = 2.011 * exp(-pow(X, 1.035) / 4.7) - cos(X / 2) * exp(-X.squareRoot() / 2.73) - 0.011 * exp(-X / 47.2)

        f += (0.011 * exp(-X / 47.2) - pow(2, -1.0 / 3) / pow(3, 23.0 / 6) * 1e4 * .pi * pow(X, -8.0 / 3)) * 0.5 * (1 + tanh(10 * log(X / 120)))

        // (the correction to ρ_V is for hot electrons, where it was fitted: below Θ ~ 1 it fades out)
        let w = min(max((theta - 0.3) / 0.7, 0), 1), hot = w * w * (3 - 2 * w) * 0.4379 * log(1 + 0.001858 * pow(X, 1.503))

        return Coefficients(aI: base * 2.5651 * (1 + 1.92 * y + 0.9977 * y * y), aQ: base * 2.5651 * (1 + 0.932 * y + 0.4998 * y * y),
                            aV: base * 4 / 3 * cosB / sinB / theta * (1.8138 / x + 3.423 * y * y + 0.02955 / x.squareRoot() + 2.0377 * y),
                            rQ: c * nuB * nuB / pow(nu, 3) * sinB * sinB * f * (k1 / k2 + 6 * theta),
                            rV: 2 * c * nuB / (nu * nu) * cosB * max(k0 - hot, 0) / k2)
    }

    /// K₀ and K₁, from ∫₀^∞ e^{−x cosh t} cosh νt dt
    static func k01(_ x: Double) -> (Double, Double) {
        let h = 0.02
        var a = 0.5 * exp(-x), b = a

        for i in 1..<1000 {
            let t = Double(i) * h, w = exp(-x * cosh(t))
            a += w
            b += w * cosh(t)
        }

        return (a * h, b * h)
    }
}
