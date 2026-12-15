// The thin disc's spectrum, as the sum of its rings' black bodies, and what an astronomer would measure of it. Nothing here says
// what a quasar is: given the hole and the gas that reaches it, the disc's temperature at each radius (Novikov & Thorne 1973; Page &
// Thorne 1974) sets its light at each frequency, and so how bright it would look through a blue filter.
import Foundation

extension Accretion {
    static let hP = 6.62607e-27, kB = 1.380649e-16, sigmaSB = 5.6704e-5, parsec = 3.0857e18

    /// The disc's local surface flux at r (M), erg s⁻¹ cm⁻², one face, for the state `s`. Reaching the ISCO: Page & Thorne's, with the
    /// inner edge's torque j. Truncated by a hot flow: the Newtonian thin disc from its inner edge, F = 3GMṀ/8πR³ (1 − √(r_tr/r))
    /// (Shakura & Sunyaev 1973). Fed past Eddington's limit, scaled down by what the light's pressure blows off (as `state`).
    static func surfaceFlux(_ r: Double, s: State, supply: Double, mSun m: Double, a: Double, q: Double, j: Double) -> Double {
        surfaceFluxes(s: s, supply: supply, mSun: m, a: a, q: q, j: j)(r)
    }

    /// The same as a function of r, with what is the same for every ring (the efficiencies, ~40 µs) worked out once
    static func surfaceFluxes(s: State, supply: Double, mSun m: Double, a: Double, q: Double, j: Double) -> (Double) -> Double {
        guard s.thinDisc else { return { _ in 0 } }

        let M = m * mSun, mdot = max(supply, 0) * mSun / year
        let reachesIsco = s.truncation <= s.isco * 1.0001
        let thin = reachesIsco ? Kerr.efficiency(a: a, q: q, j: j) : 1 - Kerr.circularEL(s.truncation, a: a, q: q).e
        let inner = Kerr.efficiency(a: a, q: q, j: 0) - thin, crit = criticalRate(r: s.isco)
        let full = thin + max(inner, 0) * min(1, s.mdot / crit)
        let blown = full > 0 ? min(s.efficiency / full, 1) : 1   // (1 below Eddington's limit)
        let rg = G * M / (c * c), trunc = s.truncation

        return { r in
            guard r > trunc else { return 0 }
            if reachesIsco { return blown * Kerr.diskFlux(r, a: a, q: q, j: j) * mdot * pow(c, 6) / (G * M * G * M) }

            let R = r * rg
            return blown * 3 * G * M * mdot / (8 * .pi * R * R * R) * max(1 - (trunc / r).squareRoot(), 0)
        }
    }

    /// L_ν, erg s⁻¹ Hz⁻¹: both faces, every ring a black body at its effective temperature, from the inner edge out to `rOut` (M;
    /// by default where the disc turns self-gravitating). Flat space for the areas, and no colour correction: the rest-frame spectrum
    /// that thin-disc fits to quasars use (e.g. Laor & Netzer 1989).
    public static func discLnu(_ nu: Double, supply: Double, mSun m: Double, a: Double, q: Double = 0, j: Double = 0, rOut: Double? = nil) -> Double {
        let s = state(supply: supply, mSun: m, a: a, q: q, j: j)

        guard s.thinDisc else { return 0 }

        let rg = G * m * mSun / (c * c)
        let r1 = rOut ?? min(selfGravityRadius(supply: supply, mSun: m, a: a, q: q), 1e6)
        let r0 = s.truncation

        guard r1 > r0 else { return 0 }

        // in ln r: n rings, each a black body (2hν³/c²) / (e^{hν/kT} − 1), π of it from each face
        let n = 600, dl = log(r1 / r0) / Double(n)
        var L = 0.0

        for i in 0..<n {
            let r = r0 * exp((Double(i) + 0.5) * dl), F = surfaceFlux(r, s: s, supply: supply, mSun: m, a: a, q: q, j: j)

            guard F > 0 else { continue }

            let T = pow(F / sigmaSB, 0.25), x = hP * nu / (kB * T)

            guard x < 700 else { continue }

            let B = 2 * hP * nu * nu * nu / (c * c) / expm1(x), R = r * rg
            L += 2 * .pi * B * 2 * .pi * R * R * dl   // 2 faces × π B × 2πR dR, dR = R d(ln r)
        }

        return L
    }

    /// The disc's absolute magnitude in the AB system at λ (Å), averaged over directions: M = −2.5 log₁₀(L_ν / 4π(10 pc)²) − 48.60
    /// (Oke & Gunn 1983). At 4400 Å this is the B band, where optical surveys long drew their line between bright and faint nuclei.
    public static func absoluteMagnitude(lambdaAngstrom: Double = 4400, supply: Double, mSun m: Double, a: Double, q: Double = 0, j: Double = 0) -> Double {
        let Lnu = discLnu(c / (lambdaAngstrom * 1e-8), supply: supply, mSun: m, a: a, q: q, j: j)

        guard Lnu > 0 else { return .infinity }

        let d = 10 * parsec
        return -2.5 * log10(Lnu / (4 * .pi * d * d)) - 48.60
    }
}
