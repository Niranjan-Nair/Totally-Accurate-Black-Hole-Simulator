import Foundation

/// Gas held up round a spinning hole by its pressure and its turning, at rest otherwise: Fishbone & Moncrief 1976 (ApJ 207, 962), eq. 3.6,
/// whose l = u^t u_φ is the same everywhere. Where the simulations of the EHT's library start from (Porth et al. 2019, § 4; Narayan et
/// al. 2022, § 2). With the hole's charge in the metric, as everywhere here (2r → 2r − q²).
public struct Torus {
    public let a: Double, q2: Double, inner: Double, peak: Double, gamma: Double
    private let l: Double, edge: Double, scale: Double

    /// inner: where it begins in the equator; peak: where its pressure is highest, M
    public init(a: Double, q: Double = 0, inner: Double, peak: Double, gamma: Double) {
        self.a = a
        self.inner = inner
        self.peak = peak
        self.gamma = gamma
        q2 = q * q

        // the circular orbit's l at the peak: no push from the pressure there
        let root = (peak - q2).squareRoot(), om = root / (peak * peak + a * root), m = 2 * peak - q2, f = m / (peak * peak)
        let tp = -a * f, pp = peak * peak + a * a + a * a * f, tt = -(1 - f)
        l = (tp + pp * om) / -(tt + 2 * tp * om + pp * om * om)
        edge = Torus.enthalpy(inner, 1, a: a, q2: q2, l: l)
        scale = exp(Torus.enthalpy(peak, 1, a: a, q2: q2, l: l) - edge) - 1
    }

    /// ln h, to a constant; s: sin θ
    private static func enthalpy(_ r: Double, _ s: Double, a: Double, q2: Double, l: Double) -> Double {
        let (c2, m) = (1 - s * s, 2 * r - q2), S = r * r + a * a * c2, D = r * r - m + a * a, A = pow(r * r + a * a, 2) - D * a * a * s * s
        let x = (1 + 4 * l * l * S * S * D / (A * A * s * s)).squareRoot()

        return 0.5 * log((1 + x) * A / (S * D)) - 0.5 * x - l * a * m / A
    }

    /// Density (1 at the peak), internal energy, and the turning: u^t and u^φ (the same in Boyer–Lindquist and Kerr–Schild coordinates,
    /// as nothing moves in or out); nil outside the torus
    public func gas(r: Double, sin s: Double) -> (rho: Double, u: Double, ut: Double, uphi: Double)? {
        guard r >= inner, s > 1e-6 else { return nil }

        let h = exp(Torus.enthalpy(r, s, a: a, q2: q2, l: l) - edge) - 1
        guard h > 0 else { return nil }

        // h − 1 = γ/(γ − 1) P/ρ, with P ∝ ρ^γ
        let rho = pow(h / scale, 1 / (gamma - 1)), u = rho * h / gamma
        let m = 2 * r - q2, S = r * r + a * a * (1 - s * s), D = r * r - m + a * a, A = pow(r * r + a * a, 2) - D * a * a * s * s
        let v2 = 0.5 * (-1 + (1 + 4 * l * l * S * S * D / (A * A * s * s)).squareRoot()), v = v2.squareRoot() * (l < 0 ? -1 : 1), ut = ((1 + v2) * A / (S * D)).squareRoot()

        return (rho, u, ut, a * m / A * ut + (S / A).squareRoot() * v / s)
    }
}
