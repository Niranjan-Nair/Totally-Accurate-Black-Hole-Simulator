// The Kerr–Newman spacetime in Kerr–Schild coordinates, in double precision: radius, orbits, metric, and the geodesic equation.
import Foundation
import simd
import KerrPhysics

// Shorthands for the hole in effect, as the formulas write them
private var A: Double { settings.spin }
private var A2: Double { settings.spin * settings.spin }
private var Q2: Double { settings.charge * settings.charge }

/// The Kerr–Schild radius r of a point (x, y, z): where (x² + y²)/(r² + a²) + z²/r² = 1
func rKS(_ p: D3) -> Double {
    let q = dot(p, p) - A2
    return sqrt(0.5 * (q + sqrt(q * q + 4 * A2 * p.z * p.z)))
}

/// The prograde circular orbit in the equatorial plane at radius r: (Ω, u^t, E, L); E = 1e9 where there is none
func circularOrbit(_ r: Double) -> D4 {
    let s = r - Q2
    if s <= 0 { return D4(0, 0, 1e9, 0) }

    let sq = sqrt(s), om = sq / (r * r + A * sq), m = 2 * r - Q2, r2 = r * r
    let gtt = -(1 - m / r2), gtp = -A * m / r2, gpp = r2 + A2 + A2 * m / r2
    let den = -(gtt + 2 * gtp * om + gpp * om * om)
    if den <= 0 { return D4(0, 0, 1e9, 0) }

    let ut = 1 / sqrt(den)
    return D4(om, ut, -(gtt + gtp * om) * ut, (gtp + gpp * om) * ut)
}

/// Kerr–Schild metric g = η + f l⊗l, ingoing form, l = (1, K)
struct Metric {
    var K: D3, f: Double

    init(at C: D3) {
        let r = rKS(C), d = r * r + A2

        K = D3((r * C.x + A * C.y) / d, (r * C.y - A * C.x) / d, C.z / r)
        f = (2 * r - Q2) * r * r / (r * r * r * r + A2 * C.z * C.z)
    }
    func l(_ X: D4) -> Double { X.x + K.x * X.y + K.y * X.z + K.z * X.w }
    func dot(_ X: D4, _ Y: D4) -> Double { -X.x * Y.x + X.y * Y.y + X.z * Y.z + X.w * Y.w + f * l(X) * l(Y) }

    func lower(_ X: D4) -> D4 {
        let s = f * l(X)
        return D4(-X.x + s, X.y + s * K.x, X.z + s * K.y, X.w + s * K.z)
    }
}

/// A free fall's rates of change at x, with momentum p (and p_t = pt): dx/dλ, and dp/dλ from the geodesic equation
func geodesicRates(_ x: D3, _ p: D3, _ pt: Double) -> (v: D3, a: D3) {
    let r = rKS(x), r2 = r * r, d = r2 + A2, zz = A2 * x.z * x.z / r2, S = r2 + zz
    let k = D3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, x.z / r)
    let f = (2 * r - Q2) / S, s = dot(k, p) - pt
    let ds = D3((p.x * r - p.y * A) / d, (p.y * r + p.x * A) / d, p.z / r)
    let dsr = (p.x * x.x + p.y * x.y) / d - 2 * r / d * (k.x * p.x + k.y * p.y) - p.z * x.z / r2
    let dF = s * s * (2 - 2 * f * (r - zz / r)) / S + 2 * f * s * dsr
    let rX = D3(x.x * r, x.y * r, x.z * d / r) / S
    let az = -2 * s * s * f / S * A2 * x.z / r2
    var a = f * s * ds

    a += 0.5 * dF * rX
    a.z += 0.5 * az
    return (p - f * s * k, a)
}
