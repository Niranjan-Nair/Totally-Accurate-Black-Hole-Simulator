// The app's ray tracer, as Shaders.metal has it, in Float like the GPU: its geodesic equations (geo), its steps (the near-field rule
// of traceRays, RK4) and its far-field bending past RESC (farField). Checked against the exact shadow of a Kerr–Newman hole, and
// the sky against the same rays followed out a thousand times further. (A mirror, kept by hand: if the shader's geo, step rule or
// farField change, change them here too.)
import XCTest
import simd
@testable import KerrPhysics

private struct Port {
    let A: Float, Q2: Float, RH: Float
    let NSTEP: Float = 0.3, STEPMAX: Float = 3.0, RESC: Float = 240

    init(a: Double, q: Double) {
        A = Float(a)
        Q2 = Float(q * q)
        RH = Float(Kerr.horizon(a: a, q: q))
    }

    struct Geo {
        var v, a: SIMD3<Float>
        var r: Float
    }

    func geo(_ x: SIMD3<Float>, _ p: SIMD3<Float>, _ pt: Float) -> Geo {
        let q = simd_dot(x, x) - A * A, S = (q * q + 4 * A * A * x.z * x.z).squareRoot(), r2 = 0.5 * (q + S), r = r2.squareRoot()
        let ir = 1 / r, id = 1 / (r2 + A * A), iS = 1 / S, zr = x.z * ir, zz = A * A * zr * zr
        let k = SIMD3<Float>((r * x.x + A * x.y) * id, (r * x.y - A * x.x) * id, zr)
        let f = (2 * r - Q2) * iS, s = simd_dot(k, p) - pt, fs = f * s
        let ds = SIMD3<Float>((p.x * r - p.y * A) * id, (p.y * r + p.x * A) * id, p.z * ir)
        let dsr = (p.x * x.x + p.y * x.y - 2 * r * (k.x * p.x + k.y * p.y)) * id - p.z * zr * ir
        let dF = s * (s * (1 - f * (r - zz * ir)) * iS + f * dsr)
        var a = fs * ds + dF * iS * SIMD3<Float>(x.x * r, x.y * r, zr * (r2 + A * A))

        a.z -= fs * s * iS * A * A * zr * ir
        return Geo(v: p - fs * k, a: a, r: r)
    }

    /// ½ g^μν p_μ p_ν, as geo differentiates it
    func hamiltonian(_ x: SIMD3<Float>, _ p: SIMD3<Float>, _ pt: Float) -> Float {
        let q = simd_dot(x, x) - A * A, S = (q * q + 4 * A * A * x.z * x.z).squareRoot(), r2 = 0.5 * (q + S), r = r2.squareRoot()
        let k = SIMD3<Float>((r * x.x + A * x.y) / (r2 + A * A), (r * x.y - A * x.x) / (r2 + A * A), x.z / r)
        let f = (2 * r - Q2) / S, s = simd_dot(k, p) - pt

        return 0.5 * (simd_dot(p, p) - pt * pt - f * s * s)
    }

    func farField(_ x: SIMD3<Float>, _ dx: SIMD3<Float>) -> SIMD3<Float> {
        let R = simd_length(x), xh = x / R
        var v = simd_normalize(dx)
        let c0 = simd_dot(xh, v), D = max(R * R - 2 * R + Q2, 1e-6)
        let rho = 0.5 * (R - 1 + D.squareRoot()), q = (rho / R) * (1 - 0.25 * (1 - Q2) / (rho * rho))
        let ephi = SIMD3<Float>(-xh.y, xh.x, 0)

        v = simd_normalize(c0 * xh + q * (v - c0 * xh) + (2 * A * c0 / (R * R)) * ephi)
        let cx = simd_dot(xh, v), sx = max(1 - cx * cx, 0).squareRoot()
        if sx < 1e-7 { return v }

        let n = R * R / (rho * D.squareRoot()), b = n * rho * sx, k = 7.5 - 1.5 * Q2
        var delta: Float

        if b > 4 {
            let C = b * b - k, sc = C.squareRoot()
            let dphi = b / sc * (atan2(2 * C / rho - 4, 2 * sc * n * cx) + asin(4 / (16 + 4 * C).squareRoot()))

            delta = dphi - atan2(sx, cx)
        } else { delta = (2 / b) * (1 - cx) }

        let perp = (xh - cx * v) / sx
        return simd_normalize(cos(delta) * v - sin(delta) * perp)
    }

    /// A ray from (R, 0, 0) heading in, in the equatorial plane, with L/E = b (p_t = −1: x p_y is the φ momentum in this chart)
    func launch(R: Float, b: Float) -> (SIMD3<Float>, SIMD3<Float>, Float) {
        let x = SIMD3<Float>(R, 0, 0), py = b / R, pt: Float = -1

        // H is quadratic in p_x: find both roots, keep the one going in
        let h0 = hamiltonian(x, SIMD3(0, py, 0), pt), h1 = hamiltonian(x, SIMD3(1, py, 0), pt), hm = hamiltonian(x, SIMD3(-1, py, 0), pt)
        let qa = 0.5 * (h1 + hm) - h0, qb = 0.5 * (h1 - hm), disc = (qb * qb - 4 * qa * h0).squareRoot()

        for px in [(-qb - disc) / (2 * qa), (-qb + disc) / (2 * qa)] {
            let p = SIMD3<Float>(px, py, 0)
            if geo(x, p, pt).v.x < 0 { return (x, p, pt) }
        }

        fatalError("no ingoing root")
    }

    /// Ω of the circular orbit (kep)
    func orbit(_ r: Float) -> Float { (r - Q2).squareRoot() / (r * r + A * (r - Q2).squareRoot()) }

    /// How the 2-D flow's motion changes the light's shift (node): the orbit's photon energy over that of gas turning at `om1` and moving
    /// out at `vr` (dr/dt), by hotUt, fromBL and flowEnergy, in the disc's plane
    func flowShift(_ x: SIMD3<Float>, _ p: SIMD3<Float>, _ pt: Float, r: Float, vr: Float, om1: Float) -> Float {
        let D = r * r - 2 * r + A * A + Q2, m = 2 * r - Q2, d = r * r + A * A

        func energy(_ vr: Float, _ om: Float) -> Float {
            let nn = 1 - m / (r * r) + 2 * A * m / (r * r) * om - (d + A * A * m / (r * r)) * om * om - r * r / D * vr * vr, ut = 1 / nn.squareRoot()
            let K = SIMD3<Float>((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, 0), w = om + A / D * vr
            return abs(pt * ut * (1 + m / D * vr) + ut * simd_dot(p, vr * K + w * SIMD3<Float>(-x.y, x.x, 0)))
        }

        return energy(0, orbit(r)) / energy(vr, om1)
    }

    enum Fate { case captured, escaped(SIMD3<Float>) }

    /// traceRays' loop: its capture test, its step rule (near field), RK4, and the far-field bending past RESC (or past `out`)
    func follow(_ x0: SIMD3<Float>, _ p0: SIMD3<Float>, _ pt: Float, out: Float? = nil, steps: Int = 500, fine: Float = 1) -> Fate {
        var x = x0, p = p0, g = geo(x, p, pt), rPrev: Float = 0
        let resc = out ?? RESC

        for i in 0..<steps {
            let r = g.r, v2 = simd_dot(g.v, g.v)
            if (r < RH * 1.04 && r < rPrev) || v2 > 800 { return .captured }
            if r > resc && r > rPrev && i > 0 { return .escaped(farField(x, g.v)) }

            rPrev = r

            let far = r > 32
            var dt: Float

            if far { dt = min(0.3 * r, r - 31) / max(v2.squareRoot(), 1e-3) }   // (ROUT = 30)
            else {
                dt = min(STEPMAX, max(r < RH ? 0.1 : 0.025, NSTEP * abs(r - RH)))
                if g.r > RH { dt = max(dt, 0.2 * smooth(20, 60, v2)) }

                dt /= max(v2.squareRoot(), 1)
            }

            dt *= fine

            let g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt)
            let g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt)
            let g4 = geo(x + dt * g3.v, p + dt * g3.a, pt)

            x += dt / 6 * (g.v + 2 * (g2.v + g3.v) + g4.v)
            p += dt / 6 * (g.a + 2 * (g2.a + g3.a) + g4.a)
            g = geo(x, p, pt)
        }

        return .captured   // (out of steps: the shader leaves it black)
    }

    private func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The edge of the shadow along the equator, on the side of b's sign: bisected
    func edge(R: Float, side: Float) -> Float {
        var lo: Float = 1, hi: Float = 9   // (captured at 1, escapes at 9, for every hole tested)

        for _ in 0..<30 {
            let b = 0.5 * (lo + hi), (x, p, pt) = launch(R: R, b: side * b)
            if case .captured = follow(x, p, pt, steps: 4000) { lo = b } else { hi = b }
        }

        return 0.5 * (lo + hi)
    }
}

final class ShaderPortTests: XCTestCase {
    /// The shadow's equatorial edges, as the shader's integrator finds them, against the exact critical curve (edge-on view): both
    /// sides within 0.02 M, a fraction of a pixel in the default view (0.025 M a pixel at 22 M, 1200 pixels across 77°)
    func testShadowEdgesMatchCriticalCurve() {
        for (a, q) in [(0.0, 0.0), (0.6, 0.0), (0.9, 0.0), (-0.9, 0.0), (0.0, 0.6), (0.6, 0.5)] {
            let port = Port(a: a, q: q)
            let curve = Kerr.criticalCurve(a: a, q: q, thetaO: .pi / 2, n: 4000)
            let alphas = curve.filter { abs($0.y) < 0.05 }.map { abs($0.x) }
            let lo = alphas.min()!, hi = alphas.max()!

            // from far enough that the launch's own bending is small next to the tolerance: b is exact (a conserved ratio), so this
            // only costs steps
            let e1 = Double(port.edge(R: 200, side: 1)), e2 = Double(port.edge(R: 200, side: -1))
            let found = [min(e1, e2), max(e1, e2)]

            XCTAssertEqual(found[0], lo, accuracy: 0.02, "a = \(a), q = \(q): inner edge \(found[0]) vs \(lo)")
            XCTAssertEqual(found[1], hi, accuracy: 0.02, "a = \(a), q = \(q): outer edge \(found[1]) vs \(hi)")
        }
    }

    /// Where rays end up in the sky: stopped at RESC with the far-field bending, against the same rays followed out to 2 × 10⁵ M in
    /// steps three times finer (the bending left beyond that, ~2 × 10⁻⁵, also from farField). Within 2 × 10⁻⁴ rad: a fifth of a pixel.
    func testFarFieldSky() {
        var worst: Float = 0

        for (a, q) in [(0.0, 0.0), (0.9, 0.0), (-0.7, 0.0), (0.5, 0.6)] {
            let port = Port(a: a, q: q)

            for b: Float in [-40, -20, -11, 10, 15, 25, 40] {   // (clear of the photon orbits: next to them, any step's error is magnified without limit)
                let (x, p, pt) = port.launch(R: 60, b: b)

                guard case let .escaped(d1) = port.follow(x, p, pt), case let .escaped(d2) = port.follow(x, p, pt, out: 2e5, steps: 20000, fine: 0.33) else {
                    if abs(b) > 8 { XCTFail("a = \(a), q = \(q), b = \(b): captured") }

                    continue
                }

                let err = atan2(simd_length(simd_cross(d1, d2)), simd_dot(d1, d2))   // (acos can't see below 3 × 10⁻⁴ in Float)

                worst = max(worst, err)
                XCTAssertLessThan(err, 2e-4, "a = \(a), q = \(q), b = \(b): sky off by \(err) rad")
            }
        }

        print("far-field sky: worst \(worst) rad")
    }

    /// The shift the flow's own motions give the light, against the exact one: a photon of energy E and angular momentum L has E' = u^t (E − ΩL − p_r dr/dt)
    /// for gas in the disc's plane, p_r = ±√R/Δ with R = ((r² + a²)E − aL)² − Δ(L − aE)² (Bardeen, Press & Teukolsky 1972, eq. 2.9), + if
    /// the light is on its way out. So light leaving outwards is bluer from gas that moves outwards.
    func testFlowShiftMatchesExactDoppler() {
        var worst = 0.0, most = 0.0

        for (a, q) in [(0.0, 0.0), (0.9, 0.0), (-0.7, 0.0), (0.5, 0.6)] {
            let port = Port(a: a, q: q)

            for r in [Kerr.isco(a: a, q: q) * 1.05, 12, 30] {
                let d = r * r + a * a, m = 2 * r - q * q, D = d - m, f = m / (r * r), root = (r - q * q).squareRoot(), om = root / (r * r + a * root)
                let x = d.squareRoot() * SIMD2(cos(0.7), sin(0.7)), k = SIMD2(r * x.x + a * x.y, r * x.y - a * x.x) / d

                for way in stride(from: 0.2, to: 6.2, by: 0.5) {
                    // p_t that makes it light, going back in time as the app's rays do: p² − p_t² − f (k·p − p_t)² = 0
                    let p = SIMD2(cos(way), sin(way)), kp = simd_dot(k, p), disc = f * f * kp * kp - (1 + f) * (f * kp * kp - 1)
                    let pt = (f * kp + disc.squareRoot()) / (1 + f), ray = p - f * (kp - pt) * k

                    // the light itself went the other way: out, where the ray goes in
                    let E = pt, L = x.y * p.x - x.x * p.y, R = pow(d * E - a * L, 2) - D * pow(L - a * E, 2)
                    let pr = (simd_dot(x, ray) < 0 ? 1.0 : -1.0) * max(R, 0).squareRoot() / D

                    func seen(_ om: Double, _ vr: Double) -> Double {
                        let space = (d + a * a * f) * om * om + r * r / D * vr * vr
                        return (E - om * L - pr * vr) / (1 - f + 2 * a * f * om - space).squareRoot()
                    }

                    for (ep, er) in [(0.03, 0.0), (-0.1, 0.0), (0.0, 0.03), (0.0, -0.1), (0.1, 0.1)] {
                        let om1 = om * (1 + ep), vr = er * om * r, exact = seen(om, 0) / seen(om1, vr)
                        let got = port.flowShift(SIMD3(Float(x.x), Float(x.y), 0), SIMD3(Float(p.x), Float(p.y), 0), Float(pt), r: Float(r), vr: Float(vr), om1: Float(om1))

                        worst = max(worst, abs(Double(got) / exact - 1))
                        most = max(most, abs(exact - 1))
                    }
                }
            }
        }

        print(String(format: "the flow's shift: up to %.0f%%, off the exact one by %.1e at most", 100 * most, worst))
        XCTAssertLessThan(worst, 2e-5)
        XCTAssertGreaterThan(most, 0.05)
    }
}
