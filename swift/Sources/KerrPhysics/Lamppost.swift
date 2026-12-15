import Foundation

/// A compact corona on the spin axis (the "lamppost": Matt, Perola & Piro 1991; Martocchia & Matt 1996; Miniutti & Fabian 2004;
/// Dauser et al. 2013, MNRAS 430, 1694; 2016, A&A 590, A76), with the hole's own light bending: photons leave a source at height h,
/// isotropic in the frame of the static observer there, and are followed along Kerr(–Newman) null geodesics (Kerr.geodesicRHS,
/// the chart and gas orbits of Returning) until they reach the thin disc (between its inner edge and `rOut`), fall into the hole,
/// or escape. Out come the shares of each, the reflection fraction R = (photons onto the disc)/(photons escaping) as Dauser et al.
/// (2016) define it, and the disc's irradiation: per ring, the energy the orbiting gas receives over the energy emitted, E_gas/E_src
/// for each photon that lands there (its blueshift falling in, its Doppler shift on the moving gas).
public struct Lamppost: Sendable {
    public typealias V3 = Kerr.V3
    public typealias V4 = Kerr.V4

    public let h: Double
    public let toDisc: Double, toHole: Double, escaped: Double   // shares of the photons emitted
    public let escapedEnergy: Double                              // energy at infinity over energy emitted, of all photons
    public let reflectionFraction: Double

    /// Ring edges (M) and, for each ring, the energy deposited there in the gas's frame over the energy emitted
    public let edges: [Double], deposit: [Double]

    /// The irradiation's share in the ring containing r, per unit of the ring's (flat) one-face area, M⁻²; 0 off the disc
    public func depositPerArea(_ r: Double) -> Double {
        guard r >= edges.first!, r < edges.last! else { return 0 }

        let i = min(Int(log(r / edges[0]) / log(edges[1] / edges[0])), deposit.count - 1)
        return deposit[i] / (Double.pi * (edges[i + 1] * edges[i + 1] - edges[i] * edges[i]))
    }

    public init(h: Double, a: Double, q: Double = 0, rIn: Double? = nil, rOut: Double = 1000, rings: Int = 120, nMu: Int = 400) {
        self.h = h

        let rI = rIn ?? Kerr.isco(a: a, q: q), rh = Kerr.horizon(a: a, q: q)
        let dl = log(rOut / rI) / Double(rings)
        let edges = (0...rings).map { rI * exp(Double($0) * dl) }

        // The source: on the axis, x = (0, 0, h) (r = h there); the static observer u ∝ ∂_t, which exists on the axis down to the horizon
        let x0 = V3(0, 0, h), g = Kerr.metric(x0, a: a, q: q)
        let u = V4(1, 0, 0, 0) * (1 / (-Kerr.dot(g, V4(1, 0, 0, 0), V4(1, 0, 0, 0))).squareRoot())
        var legs = [V4](repeating: .zero, count: 3)

        for i in 0..<3 {
            var v = V4.zero

            v[i + 1] = 1
            v += Kerr.dot(g, v, u) * u
            for p in legs.prefix(i) { v -= Kerr.dot(g, v, p) * p }

            legs[i] = v * (1 / Kerr.dot(g, v, v).squareRoot())
        }

        // Axisymmetric: one azimuth suffices; isotropic in the source's frame is uniform in μ = cos(angle to the axis)
        struct Fate {
            var kind = 3
            var ring = -1
            var e = 0.0
        }

        var fates = [Fate](repeating: Fate(), count: nMu)
        fates.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: nMu) { j in
                let mu = -1 + 2 * (Double(j) + 0.5) / Double(nMu), st = (1 - mu * mu).squareRoot()
                let kv = u + st * legs[0] + mu * legs[2]
                let (pt, p0) = Kerr.lower(x0, kv, a: a, q: q)
                var x = x0, p = p0, f = Fate()

                for _ in 0..<4000 {
                    let r = Kerr.ksR(x, a: a)

                    if r < rh * 1.01 {
                        f.kind = 1
                        break
                    }

                    if r > 3 * rOut + 40 {   // (E at infinity = −p_t; the source's photon has energy 1)
                        f.kind = 2
                        f.e = -pt
                        break
                    }

                    let st = min(max(0.02 * (r - 0.9 * rh), 0.002), max(2.0, 0.05 * r))
                    let (a1, b1, _) = Kerr.geodesicRHS(x, p, pt: pt, a: a, q: q)
                    let (a2, b2, _) = Kerr.geodesicRHS(x + 0.5 * st * a1, p + 0.5 * st * b1, pt: pt, a: a, q: q)
                    let (a3, b3, _) = Kerr.geodesicRHS(x + 0.5 * st * a2, p + 0.5 * st * b2, pt: pt, a: a, q: q)
                    let (a4, b4, _) = Kerr.geodesicRHS(x + st * a3, p + st * b3, pt: pt, a: a, q: q)
                    let xn = x + st / 6 * (a1 + 2 * a2 + 2 * a3 + a4), pn = p + st / 6 * (b1 + 2 * b2 + 2 * b3 + b4)

                    if !(xn.x.isFinite && xn.z.isFinite && pn.x.isFinite && pn.z.isFinite) {
                        f.kind = 1
                        break
                    }

                    if x.z * xn.z < 0 || xn.z == 0 {
                        let t = x.z / (x.z - xn.z), hit = V3(x.x + t * (xn.x - x.x), x.y + t * (xn.y - x.y), 0)
                        let rc = max(hit.x * hit.x + hit.y * hit.y - a * a, 0).squareRoot()

                        if rc >= rI && rc < rOut {
                            let pm = p + t * (pn - p), ua = Returning.orbitU(hit, rc, a: a, q: q)

                            f.kind = 0
                            f.ring = min(Int(log(rc / rI) / dl), rings - 1)
                            f.e = -(pt * ua[0] + pm.x * ua[1] + pm.y * ua[2] + pm.z * ua[3])
                            break
                        }
                        // (inside the ISCO the thin disc has no surface: through; beyond rOut: on, and gone)
                    }

                    x = xn
                    p = pn
                }

                out[j] = f
            }
        }

        var dep = [Double](repeating: 0, count: rings), n = [0.0, 0.0, 0.0, 0.0], eEsc = 0.0
        let w = 1 / Double(nMu)

        for f in fates {
            n[f.kind] += w
            if f.kind == 0 { dep[f.ring] += w * f.e }
            if f.kind == 2 { eEsc += w * f.e }
        }

        // (photons still circling at the step limit, kind 3, are counted as lost into the hole)
        (toDisc, toHole, escaped, escapedEnergy) = (n[0], n[1] + n[3], n[2], eEsc)
        reflectionFraction = n[2] > 0 ? n[0] / n[2] : .infinity
        self.edges = edges
        deposit = dep
    }
}
