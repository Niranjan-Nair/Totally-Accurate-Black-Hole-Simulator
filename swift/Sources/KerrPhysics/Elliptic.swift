// Ported from ../src/elliptic.rs, generalised to Kerr–Newman (charge q; q = 0 is the Rust code).
import Foundation

/// Carlson's symmetric elliptic integrals in Double, and the closed-form radial
/// integrals of equatorial Kerr(–Newman) photon orbits built on them: an independent
/// reference for the ray integrator (tests only; the shader never uses them).
///
/// Carlson 1995, "Numerical computation of real or complex elliptic integrals"
/// (Numer. Algorithms 10, 13); Carlson 1988 (Math. Comp. 51, 267) for the
/// reduction of ∫ dt / √(quartic); Gralla & Lupsasca 2020 (PRD 101, 044032) for
/// the Kerr photon radial potential.
public enum Elliptic {
    /// R_F(x, y, z) = ½ ∫₀^∞ dt / √((t+x)(t+y)(t+z)), by duplication (Carlson 1995, §2).
    public static func rf(_ x: Double, _ y: Double, _ z: Double) -> Double {
        var (x, y, z) = (x, y, z)

        for _ in 0..<100 {
            let a = (x + y + z) / 3.0
            let (dx, dy, dz) = (1.0 - x / a, 1.0 - y / a, 1.0 - z / a)

            if max(abs(dx), abs(dy), abs(dz)) < 1e-4 {
                let e2 = dx * dy - dz * dz
                let e3 = dx * dy * dz

                return (1.0 - e2 / 10.0 + e3 / 14.0 + e2 * e2 / 24.0 - 3.0 * e2 * e3 / 44.0) / a.squareRoot()
            }

            let l = (x * y).squareRoot() + (y * z).squareRoot() + (z * x).squareRoot()

            x = 0.25 * (x + l)
            y = 0.25 * (y + l)
            z = 0.25 * (z + l)
        }

        return .nan
    }

    /// R_C(x, y) = R_F(x, y, y) for y > 0 (Carlson 1995, §2).
    public static func rc(_ x: Double, _ y: Double) -> Double {
        var (x, y) = (x, y)

        for _ in 0..<100 {
            let a = (x + 2.0 * y) / 3.0
            let s = (y - a) / a

            if abs(s) < 1e-4 {
                return (1.0 + s * s * (3.0 / 10.0 + s * (1.0 / 7.0 + s * (3.0 / 8.0 + s * 9.0 / 22.0)))) / a.squareRoot()
            }

            let l = 2.0 * (x * y).squareRoot() + y

            x = 0.25 * (x + l)
            y = 0.25 * (y + l)
        }

        return .nan
    }

    /// R_J(x, y, z, p) = (3/2) ∫₀^∞ dt / ((t+p) √((t+x)(t+y)(t+z))), p > 0 (Carlson 1995, §2).
    public static func rj(_ x: Double, _ y: Double, _ z: Double, _ p: Double) -> Double {
        var (x, y, z, p) = (x, y, z, p)
        var (sum, fac) = (0.0, 1.0)

        for _ in 0..<100 {
            let a = (x + y + z + 2.0 * p) / 5.0
            let (dx, dy, dz, dp) = (1.0 - x / a, 1.0 - y / a, 1.0 - z / a, 1.0 - p / a)

            if max(abs(dx), abs(dy), abs(dz), abs(dp)) < 1e-4 {
                let e2 = dx * dy + dy * dz + dz * dx - 3.0 * dp * dp
                let e3 = dx * dy * dz + 2.0 * e2 * dp + 4.0 * dp * dp * dp
                let e4 = (2.0 * dx * dy * dz + e2 * dp + 3.0 * dp * dp * dp) * dp
                let e5 = dx * dy * dz * dp * dp
                let t1 = 1.0 - 3.0 * e2 / 14.0 + e3 / 6.0 + 9.0 * e2 * e2 / 88.0
                let series = t1 - 3.0 * e4 / 22.0 - 9.0 * e2 * e3 / 52.0 + 3.0 * e5 / 26.0

                return 3.0 * sum + fac * series / (a * a.squareRoot())
            }

            let (sx, sy, sz) = (x.squareRoot(), y.squareRoot(), z.squareRoot())
            let l = sx * sy + sy * sz + sz * sx
            let alpha = p * (sx + sy + sz) + sx * sy * sz
            let beta = p.squareRoot() * (p + l)

            sum += fac * rc(alpha * alpha, beta * beta)
            fac *= 0.25
            x = 0.25 * (x + l)
            y = 0.25 * (y + l)
            z = 0.25 * (z + l)
            p = 0.25 * (p + l)
        }

        return .nan
    }

    /// ∫_y^x dt / √((t−a₁)(t−a₂)(t−a₃)(t−a₄)) for x > y ≥ every aᵢ, as 2 R_F(U₁₂², U₁₃², U₁₄²)
    /// (Carlson 1988, eq. 2.1–2.3). `roots` has four entries.
    public static func quarticIntegral(_ roots: [Double], y: Double, x: Double) -> Double {
        precondition(roots.count == 4)

        let xs = roots.map { max(x - $0, 0.0).squareRoot() }
        let ys = roots.map { max(y - $0, 0.0).squareRoot() }

        func u(_ i: Int, _ j: Int, _ k: Int, _ l: Int) -> Double {
            (xs[i] * xs[j] * ys[k] * ys[l] + ys[i] * ys[j] * xs[k] * xs[l]) / (x - y)
        }

        let (u12, u13, u14) = (u(0, 1, 2, 3), u(0, 2, 1, 3), u(0, 3, 1, 2))
        return 2.0 * rf(u12 * u12, u13 * u13, u14 * u14)
    }

    /// Roots of the equatorial photon potential (energy 1, Carter constant 0), ascending.
    ///
    /// Kerr (q = 0): R(r) = r (r³ + (a² − λ²) r + 2(λ − a)²).
    /// Kerr–Newman: R(r) = (r² + a² − aλ)² − Δ(λ − a)² with Δ = r² − 2r + a² + q², i.e.
    /// R = r⁴ + (a² − λ²) r² + 2(λ − a)² r − q²(λ − a)², a depressed quartic solved by
    /// Ferrari's method (resolvent cubic by bisection, roots Newton-polished).
    ///
    /// For a scattered photon all four are real and the largest is its turning point.
    /// nil if any root is complex (capture).
    public static func equatorialRoots(a: Double, q: Double = 0, lam: Double) -> [Double]? {
        let (p, c) = (a * a - lam * lam, (lam - a) * (lam - a))

        if q == 0 {
            // r³ + p r + q = 0, trigonometric form.
            let qc = 2.0 * c

            if p >= 0.0 { return nil }

            let m = 2.0 * (-p / 3.0).squareRoot()
            let arg = 3.0 * qc / (p * m)

            if abs(arg) > 1.0 { return nil }

            let th = acos(arg) / 3.0
            var r = (0..<3).map { k in m * cos(th - 2.0 * Double.pi * Double(k) / 3.0) }

            r.append(0.0)
            r.sort()
            return r
        }

        // r⁴ + p r² + b r + s = 0.
        let (b, s) = (2.0 * c, -q * q * c)

        func quartic(_ r: Double) -> Double { ((r * r + p) * r + b) * r + s }
        func dquartic(_ r: Double) -> Double { (4.0 * r * r + 2.0 * p) * r + b }

        var roots: [Double] = []

        if b == 0 {
            // Biquadratic (λ = a).
            let d = p * p - 4.0 * s

            if d < 0 { return nil }

            let (u1, u2) = ((-p + d.squareRoot()) / 2.0, (-p - d.squareRoot()) / 2.0)

            if u1 < 0 || u2 < 0 { return nil }

            roots = [u1.squareRoot(), -u1.squareRoot(), u2.squareRoot(), -u2.squareRoot()]
        } else {
            // Resolvent: 8m³ + 8p m² + (2p² − 8s) m − b² = 0 has a root m > 0.
            func res(_ m: Double) -> Double { ((8.0 * m + 8.0 * p) * m + 2.0 * p * p - 8.0 * s) * m - b * b }
            var (lo, hi) = (0.0, 1.0)

            while res(hi) <= 0 { hi *= 2 }

            for _ in 0..<200 {
                let mid = 0.5 * (lo + hi)

                if mid == lo || mid == hi { break }
                if res(mid) > 0 { hi = mid } else { lo = mid }
            }

            let m = 0.5 * (lo + hi)
            let k = (2.0 * m).squareRoot()

            // (r² − k r + p/2 + m + b/2k)(r² + k r + p/2 + m − b/2k) = 0.
            for (sgn, c0) in [(-1.0, p / 2.0 + m + b / (2.0 * k)), (1.0, p / 2.0 + m - b / (2.0 * k))] {
                let bq = sgn * k
                let d = bq * bq - 4.0 * c0

                if d < 0 { return nil }

                // Numerically stable pair.
                let t = -0.5 * (bq + (bq >= 0 ? 1.0 : -1.0) * d.squareRoot())

                if t == 0 { roots += [0.0, 0.0] } else { roots += [t, c0 / t] }
            }
        }

        // Polish on the full quartic.
        roots = roots.map { r0 in
            var r = r0
            for _ in 0..<3 {
                let d = dquartic(r)

                if d == 0 { break }

                let step = quartic(r) / d

                if !step.isFinite || abs(step) > 1e-6 * (1.0 + abs(r)) { break }

                r -= step
            }

            return r
        }

        return roots.sorted()
    }

    /// For a photon on the equator with λ = L/E coming in from r₀ to its turning point
    /// and back out to r₀: (turning point, Mino time ∫ dσ / r², from R_F; Boyer–Lindquist Δφ, by
    /// quadrature of [λ + a(2r − q² − aλ)/Δ] / √R after r = r_t + u²). nil if captured.
    /// Kerr–Newman: Δ = r² − 2r + a² + q², and the roots are those of the KN quartic.
    public static func equatorialBounce(a: Double, q: Double = 0, lam: Double, r0: Double) -> (rt: Double, mino: Double, phi: Double)? {
        guard let roots = equatorialRoots(a: a, q: q, lam: lam) else { return nil }

        let rt = roots[3]

        if rt >= r0 || rt <= 1.0 + (1.0 - a * a - q * q).squareRoot() { return nil }

        let mino = 2.0 * quarticIntegral([roots[3], roots[2], roots[1], roots[0]], y: rt, x: r0)

        // Composite Gauss–Legendre, panels graded towards u = 0, where the integrand
        // is steep for rays grazing the photon orbit.
        let (nodes, weights) = gaussLegendre(24)
        let umax = (r0 - rt).squareRoot()

        func f(_ u: Double) -> Double {
            let r = rt + u * u
            let delta = r * r - 2.0 * r + a * a + q * q
            let rest = (r - roots[0]) * (r - roots[1]) * (r - roots[2])

            return 2.0 * (lam + a * (2.0 * r - q * q - a * lam) / delta) / rest.squareRoot()
        }

        let panels = 60

        func edge(_ k: Int) -> Double { umax * expm1((Double(k) / Double(panels)) * 12.0) / expm1(12.0) }
        var phi = 0.0

        for k in 0..<panels {
            let (lo, hi) = (edge(k), edge(k + 1))

            for (x, w) in zip(nodes, weights) {
                phi += 0.5 * (hi - lo) * w * f(lo + 0.5 * (hi - lo) * (x + 1.0))
            }
        }

        return (rt, mino, 2.0 * phi)
    }

    /// Gauss–Legendre nodes and weights on [−1, 1] (Newton on P_n).
    public static func gaussLegendre(_ n: Int) -> (nodes: [Double], weights: [Double]) {
        var xs = [Double](repeating: 0, count: n), ws = [Double](repeating: 0, count: n)

        for i in 0..<n {
            var x = cos(Double.pi * (Double(i) + 0.75) / (Double(n) + 0.5))
            var dp = 0.0

            for _ in 0..<100 {
                var (p0, p1) = (1.0, x)

                if n >= 2 {
                    for k in 2...n {
                        let p2 = (Double(2 * k - 1) * x * p1 - Double(k - 1) * p0) / Double(k)

                        p0 = p1
                        p1 = p2
                    }
                }

                dp = Double(n) * (x * p1 - p0) / (x * x - 1.0)
                let dx = p1 / dp
                x -= dx

                if abs(dx) < 1e-15 { break }
            }

            xs[i] = x
            ws[i] = 2.0 / ((1.0 - x * x) * dp * dp)
        }

        return (xs, ws)
    }
}
