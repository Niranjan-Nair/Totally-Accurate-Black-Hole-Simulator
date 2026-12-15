import Foundation

/// Returning radiation: light from the inner disk that the hole bends back onto
/// the disk (Cunningham 1976, ApJ 208, 534; Agol & Krolik 2000, ApJ 528, 161).
///
/// By direct photon tracing: from each ring of the disk, photons leave the orbiting
/// gas with the limb-darkened angular pattern of a scattering atmosphere, are
/// followed along Kerr(–Newman) geodesics, and those that come back down on the disk
/// deposit their energy there. That gives a ring-to-ring transfer matrix K. The disk is
/// taken to absorb and re-radiate what lands thermally (no reflection), with the
/// same angular pattern, so the light it re-emits returns again: the total is
/// P = P₀ + K P, solved by the Neumann series P = Σ Kⁿ P₀, which converges because
/// each ring returns less than all of its light (Cunningham 1976; Agol & Krolik
/// 2000; Wilkins, Reynolds & Fabian 2020).
///
/// Bookkeeping. F is energy per proper area per proper time in the gas frame. The
/// world-volume of an equatorial ring is r dt dr dφ (sqrt(-g) / sqrt(g_θθ) at θ = π/2, also
/// for Kerr–Newman), so
///   F_ret(r_a) r_a Δr_a = Σ_e F(r_e) r_e Δr_e <E_a / E_e>,
/// the average running over emitted photons that land in ring a, with E the photon
/// energy measured by the gas at each end.
///
/// Charge: the photons follow neutral null geodesics of Kerr–Newman (Kerr.geodesicRHS with
/// q), the gas the Kerr–Newman circular orbits, and the disk's own light is Kerr.diskFlux
/// with q. Ring geometry (x² + y² = r² + a² at z = 0) is coordinate geometry, free of q.
public struct Returning: Sendable {
    public typealias V3 = Kerr.V3
    public typealias V4 = Kerr.V4

    /// Ring centres, logarithmically spaced from the ISCO to the outer edge.
    public var r: [Double]

    /// Flux returned to each ring, in the units of `Kerr.pageThorneFlux`.
    public var flux: [Double]

    /// Share of the light emitted (as measured locally) that comes back to the disk
    /// on its first return.
    public var fraction: Double

    /// Returned light over all orders, as a share of the disk's own (P − P₀) / P₀.
    public var totalFraction: Double

    /// Terms of the Neumann series used.
    public var orders: Int

    /// (Peak of the disk's own flux plus all returns) / (peak of its own), to the ¼:
    /// how much returning light raises the disk's peak temperature.
    public var peakBoost: Double

    /// Fate of the emitted photons, by weight: landed on the disk, fell into the
    /// hole, escaped, and unresolved (still circling after the step limit).
    public var fates: [Double]

    /// Returned flux at radius `r` (linear interpolation; zero outside the rings).
    public func at(_ r: Double) -> Double {
        let n = self.r.count

        if r <= self.r[0] || r >= self.r[n - 1] {
            if r <= self.r[0] {
                return flux[0] * min(max((r - self.r[0]) / (self.r[1] - self.r[0]) + 1.0, 0.0), 1.0)
            }

            return flux[n - 1]
        }

        // First index with self.r[i] >= r (Rust partition_point(|x| x < r)).
        var lo = 0, hi = n

        while lo < hi {
            let mid = (lo + hi) / 2
            if self.r[mid] < r { lo = mid + 1 } else { hi = mid }
        }

        let i = min(max(lo, 1), n - 1)
        let t = (r - self.r[i - 1]) / (self.r[i] - self.r[i - 1])

        return flux[i - 1] * (1.0 - t) + flux[i] * t
    }

    /// Unit 4-velocity of gas on the prograde circular orbit through `x` (z = 0), ingoing chart.
    static func orbitU(_ x: V3, _ r: Double, a: Double, q: Double) -> V4 {
        let om = Kerr.keplerOmega(r, a: a, q: q)
        let u = V4(1.0, -om * x.y, om * x.x, 0.0)
        let n = 1.0 / (-Kerr.dot(Kerr.metric(x, a: a, q: q), u, u)).squareRoot()

        return u * n
    }

    /// Returning light for a disk of spin `a`, charge `q`, outer edge `rOut` and inner-edge
    /// torque `torque` (see Kerr.torqueFlux).
    ///
    /// The rays are independent: they are traced in parallel (one task per ring and
    /// emission angle μ), and their results are summed afterwards in the Rust's order, so
    /// the result does not depend on scheduling.
    public static func compute(a: Double, q: Double = 0, rOut: Double, torque j: Double) -> Returning {
        let rings = 40
        let nMu = 12
        let nPhi = 36
        let (rIn, rh) = (Kerr.isco(a: a, q: q), Kerr.horizon(a: a, q: q))
        let dl = log(rOut / rIn) / Double(rings)
        func edge(_ i: Int) -> Double { rIn * exp(Double(i) * dl) }
        let centre = (0..<rings).map { rIn * exp((Double($0) + 0.5) * dl) }
        func area(_ i: Int) -> Double { centre[i] * (edge(i + 1) - edge(i)) }

        let p0 = (0..<rings).map { Kerr.diskFlux(centre[$0], a: a, q: q, j: j) * area($0) }
        let p0Sum = p0.reduce(0.0, +)

        // Emitted energy per solid angle ∝ μ (1 + 2μ): projected area times the
        // limb darkening of an electron-scattering atmosphere.
        let norm = (0..<nMu).map { jj -> Double in
            let mu = (Double(jj) + 0.5) / Double(nMu)
            return mu * (1.0 + 2.0 * mu)
        }.reduce(0.0, +) * Double(nPhi)

        // One record per ray: its fate, its share of all emitted light, and if it landed,
        // the ring and the power deposited there (photon weight × E_a / E_e).
        struct Ray {
            var fate = 3
            var share = 0.0
            var ring = -1
            var deposit = 0.0
        }

        var rays = [Ray](repeating: Ray(), count: rings * nMu * nPhi)
        rays.withUnsafeMutableBufferPointer { buf in
            let out = buf
            DispatchQueue.concurrentPerform(iterations: rings * nMu) { task in
                let e = task / nMu, jj = task % nMu
                let re = centre[e]
                let power = 1.0
                let x0 = V3((re * re + a * a).squareRoot(), 0.0, 0.0)
                let g = Kerr.metric(x0, a: a, q: q)
                let u = orbitU(x0, re, a: a, q: q)

                // Orthonormal triad of the gas: two legs in the disk plane, one along its normal.
                var legs = [V4](repeating: .zero, count: 3)

                for i in 0..<3 {
                    var v = V4.zero

                    v[i + 1] = 1.0
                    v += Kerr.dot(g, v, u) * u

                    for prev in legs.prefix(i) {
                        v -= Kerr.dot(g, v, prev) * prev
                    }

                    legs[i] = v * (1.0 / Kerr.dot(g, v, v).squareRoot())
                }

                let mu = (Double(jj) + 0.5) / Double(nMu)
                let weight = power * mu * (1.0 + 2.0 * mu) / norm
                let st = (1.0 - mu * mu).squareRoot()

                for k in 0..<nPhi {
                    let phi = (Double(k) + 0.5) / Double(nPhi) * 2.0 * Double.pi
                    let d = V3(st * cos(phi), st * sin(phi), mu)
                    let kv = u + d.x * legs[0] + d.y * legs[1] + d.z * legs[2]
                    let (pt, pStart) = Kerr.lower(x0, kv, a: a, q: q)
                    var p = pStart
                    var x = x0

                    x.z = 1e-9
                    var ray = Ray()
                    ray.share = weight * p0[e] / p0Sum

                    for _ in 0..<900 {
                        let r = Kerr.ksR(x, a: a)

                        if r < rh * 1.01 {
                            ray.fate = 1
                            break
                        }

                        if r > 3.0 * rOut + 40.0 {
                            ray.fate = 2
                            break
                        }

                        let h = min(max(0.04 * (r - 0.9 * rh), 0.003), 2.0)
                        let (a1, b1, _) = Kerr.geodesicRHS(x, p, pt: pt, a: a, q: q)
                        let (a2, b2, _) = Kerr.geodesicRHS(x + 0.5 * h * a1, p + 0.5 * h * b1, pt: pt, a: a, q: q)
                        let (a3, b3, _) = Kerr.geodesicRHS(x + 0.5 * h * a2, p + 0.5 * h * b2, pt: pt, a: a, q: q)
                        let (a4, b4, _) = Kerr.geodesicRHS(x + h * a3, p + h * b3, pt: pt, a: a, q: q)
                        let xn = x + h / 6.0 * (a1 + 2.0 * a2 + 2.0 * a3 + a4)
                        let pn = p + h / 6.0 * (b1 + 2.0 * b2 + 2.0 * b3 + b4)

                        if !(xn.x.isFinite && xn.y.isFinite && xn.z.isFinite && pn.x.isFinite && pn.y.isFinite && pn.z.isFinite) {
                            ray.fate = 1 // only at the horizon, where the step blows up
                            break
                        }

                        if x.z * xn.z < 0.0 {
                            // Crossed the equatorial plane.
                            let t = x.z / (x.z - xn.z)
                            let hit = V3(x.x + t * (xn.x - x.x), x.y + t * (xn.y - x.y), 0.0)
                            let rc = max(hit.x * hit.x + hit.y * hit.y - a * a, 0.0).squareRoot()

                            if rc >= rIn && rc < rOut {
                                let pm = p + t * (pn - p)
                                let ua = orbitU(hit, rc, a: a, q: q)
                                let energy = -(pt * ua[0] + pm.x * ua[1] + pm.y * ua[2] + pm.z * ua[3]) // E_e = 1

                                ray.ring = min(Int(log(rc / rIn) / dl), rings - 1)
                                ray.deposit = weight * energy
                                ray.fate = 0
                                break
                            }

                            if rc >= rOut {
                                ray.fate = 2 // outside the disk: gone
                                break
                            }
                            // Inside the ISCO the thin disk has no surface: the photon passes through.
                        }

                        x = xn
                        p = pn
                    }

                    out[(e * nMu + jj) * nPhi + k] = ray
                }
            }
        }

        // kmat[e][a]: of unit power emitted by ring e, the power that ring a absorbs.
        // Accumulated in the order of the sequential Rust loop.
        var kmat = [[Double]](repeating: [Double](repeating: 0.0, count: rings), count: rings)
        var fates = [0.0, 0.0, 0.0, 0.0]

        for e in 0..<rings {
            for idx in (e * nMu * nPhi)..<((e + 1) * nMu * nPhi) {
                let ray = rays[idx]
                if ray.fate == 0 { kmat[e][ray.ring] += ray.deposit }

                fates[ray.fate] += ray.share
            }
        }

        func apply(_ pw: [Double]) -> [Double] {
            (0..<rings).map { t in
                var s = 0.0
                for e in 0..<rings { s += kmat[e][t] * pw[e] }

                return s
            }
        }
        func sum(_ v: [Double]) -> Double { v.reduce(0.0, +) }

        // Neumann series: P = P₀ + K P₀ + K² P₀ + …
        let first = apply(p0)
        var (total, term, orders) = (first, first, 1)

        while orders < 50 {
            term = apply(term)
            orders += 1
            for i in 0..<rings { total[i] += term[i] }

            if sum(term) < 1e-9 * sum(total) {
                break
            }
        }

        let (fraction, totalFraction) = (sum(first) / sum(p0), sum(total) / sum(p0))
        let raw = (0..<rings).map { total[$0] / area($0) }

        // The photon count per ring is finite; a light smoothing keeps sampling noise
        // from showing as bands of temperature. The innermost ring is left alone: the
        // returned flux really does rise steeply there.
        let flux: [Double] = (0..<rings).map { (i: Int) -> Double in
            if i == 0 || i == rings - 1 { return raw[i] }
            let left: Double = 0.25 * raw[i - 1], mid: Double = 0.5 * raw[i], right: Double = 0.25 * raw[i + 1]
            return left + mid + right
        }
        func own(_ i: Int) -> Double { p0[i] / area(i) }

        let peak0 = (0..<rings).map(own).reduce(0.0, max)
        let peak = (0..<rings).map { own($0) + raw[$0] }.reduce(0.0, max)

        return Returning(r: centre, flux: flux, fraction: fraction, totalFraction: totalFraction, orders: orders,
                         peakBoost: pow(peak / max(peak0, 1e-300), 0.25), fates: fates)
    }
}
