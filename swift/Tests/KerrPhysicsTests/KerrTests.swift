// Ported from the tests in ../src/kerr.rs (all at q = 0), plus Kerr–Newman checks against closed forms.
import XCTest
import KerrPhysics

private typealias KK = Kerr
private typealias KV3 = Kerr.V3
private typealias KV4 = Kerr.V4

/// ∫ f dr on [lo, hi], Simpson's rule in √r (fine near the edge).
private func kerrIntegrate(_ lo: Double, _ hi: Double, _ n: Int, _ f: (Double) -> Double) -> Double {
    let (x0, x1) = (lo.squareRoot(), hi.squareRoot())
    let h = (x1 - x0) / Double(n)
    func g(_ x: Double) -> Double { f(x * x) * 2.0 * x }
    var s = g(x0) + g(x1)

    for i in 1..<n {
        s += g(x0 + Double(i) * h) * (i % 2 == 1 ? 4.0 : 2.0)
    }

    return s * h / 3.0
}

private enum KerrFate { case captured, escaped }

private func kerrRK4(_ x: inout KV3, _ p: inout KV3, _ pt: Double, _ a: Double, _ q: Double, _ h: Double) {
    let (k1x, k1p, _) = KK.geodesicRHS(x, p, pt: pt, a: a, q: q)
    let (k2x, k2p, _) = KK.geodesicRHS(x + 0.5 * h * k1x, p + 0.5 * h * k1p, pt: pt, a: a, q: q)
    let (k3x, k3p, _) = KK.geodesicRHS(x + 0.5 * h * k2x, p + 0.5 * h * k2p, pt: pt, a: a, q: q)
    let (k4x, k4p, _) = KK.geodesicRHS(x + h * k3x, p + h * k3p, pt: pt, a: a, q: q)

    x += h / 6.0 * (k1x + 2.0 * k2x + 2.0 * k3x + k4x)
    p += h / 6.0 * (k1p + 2.0 * k2p + 2.0 * k3p + k4p)
}

/// Null covector at x0 with coordinate spatial direction d (k^T > 0).
private func kerrNullCovector(_ x0: KV3, _ d: KV3, _ a: Double, _ q: Double) -> (pt: Double, p: KV3) {
    let g = KK.metric(x0, a: a, q: q)
    let aa = g[0][0]
    let bb = 2.0 * (g[0][1] * d[0] + g[0][2] * d[1] + g[0][3] * d[2])
    var cc = 0.0

    for i in 0..<3 {
        for j in 0..<3 {
            cc += g[i + 1][j + 1] * d[i] * d[j]
        }
    }

    let kt = (-bb - (bb * bb - 4.0 * aa * cc).squareRoot()) / (2.0 * aa)
    return KK.lower(x0, KV4(kt, d[0], d[1], d[2]), a: a, q: q)
}

/// Shoot a photon of unit energy from far away with coordinate direction `dir`.
private func kerrShoot(_ x0: KV3, _ dir: KV3, _ a: Double, _ q: Double = 0) -> (KerrFate, Double) {
    let d = dir / (dir * dir).sum().squareRoot()
    var (pt, p) = kerrNullCovector(x0, d, a, q)
    let s = -1.0 / pt

    pt *= s
    p *= s

    var x = x0
    let rh = KK.horizon(a: a, q: q)
    var worstH = 0.0

    for _ in 0..<200_000 {
        let r = KK.ksR(x, a: a)
        if r < rh * 0.999 { return (.captured, worstH) }
        if r > 1.5 * KK.ksR(x0, a: a) { return (.escaped, worstH) }

        let h = 0.01 * max(r - 0.9 * rh, 0.02)

        kerrRK4(&x, &p, pt, a, q, h)
        worstH = max(worstH, abs(KK.hamiltonian(x, p, pt: pt, a: a, q: q)))
    }

    fatalError("ray did not terminate")
}

/// Orthonormalise the coordinate axes against u (Gram–Schmidt in g).
private func kerrTriad(_ g: KK.M4, _ u: KV4) -> [KV4] {
    var e: [KV4] = []

    for i in 0..<3 {
        var v = KV4.zero

        v[i + 1] = 1.0
        v += KK.dot(g, v, u) * u
        for prev in e { v -= KK.dot(g, v, prev) * prev }

        e.append(v / KK.dot(g, v, v).squareRoot())
    }

    return e
}

final class KerrTests: XCTestCase {
    // MARK: Ported from kerr.rs

    /// The conservation-law form with no torque is Page & Thorne's closed form.
    func testConservationFormReproducesPageThorne() {
        for a in [-0.998, -0.5, 0.0, 0.5, 0.9, 0.998] {
            let ri = KK.isco(a: a)

            for r in [1.05 * ri, 1.5 * ri, 3.0 * ri, 10.0 * ri] {
                let integral = kerrIntegrate(ri, r, 2000) { s in
                    let (e, l) = KK.circularEL(s, a: a)
                    let om = KK.circularOmega(s, a: a).omega
                    let h = 1e-5 * s
                    let dl = (KK.circularEL(s + h, a: a).l - KK.circularEL(s - h, a: a).l) / (2.0 * h)

                    return (e - om * l) * dl
                }

                let (e, l) = KK.circularEL(r, a: a)
                let (om, dom) = KK.circularOmega(r, a: a)
                let f = -dom / (4.0 * Double.pi * r * pow(e - om * l, 2)) * integral
                let pt = KK.pageThorneFlux(r, a: a)

                XCTAssert(abs(f / pt - 1.0) < 1e-4, "a \(a) r \(r): \(f) vs \(pt)")
            }
        }
    }

    /// Energy: with no torque the disk radiates 1 − E_isco of the rest mass; the
    /// torque adds the work it does, Ω_isco W (Agol & Krolik 2000).
    func testDiskLuminosityMatchesTheEfficiency() {
        for a in [-0.9, 0.0, 0.9, 0.998] {
            luminosityCheck(a: a, q: 0, nEdge: 200_000, nRest: 400_000)
        }
    }

    private func luminosityCheck(a: Double, q: Double, nEdge: Int, nRest: Int) {
        let ri = KK.isco(a: a, q: q)
        let (ei, li) = KK.circularEL(ri, a: a, q: q)
        let oi = KK.circularOmega(ri, a: a, q: q).omega

        for j in [0.0, 0.1, 0.3] {
            // Two faces; energy at infinity per unit rest mass emitted is E.
            let f = { (r: Double) in 4.0 * Double.pi * r * KK.circularEL(r, a: a, q: q).e * KK.diskFlux(r, a: a, q: q, j: j) }

            // The edge is steep at high spin: integrate it on its own, finely.
            let edge = ri * 1.01
            let lum = kerrIntegrate(ri, edge, nEdge, f) + kerrIntegrate(edge, 1e6, nRest, f)
            let want = 1.0 - ei + oi * j * li

            XCTAssert(abs(lum / want - 1.0) < 2e-3, "a \(a) q \(q) j \(j): \(lum) vs \(want)")
        }
    }

    /// The closed forms against a direct build from the Shakura–Sunyaev relations in
    /// cgs, for a 10-sun hole at 10% of Eddington, α = 0.1, a = 0.
    func testShakuraSunyaevDepthAndThickness() {
        let (g, c, msun, kappa) = (6.674e-8, 2.998e10, 1.989e33, 0.34)
        let (m, mdotE, alpha, a) = (10.0 * msun, 0.1, 0.1, 0.0)
        let eta = KK.efficiency(a: a, j: 0.0)
        let mdot = mdotE * 4.0 * Double.pi * g * m * c / kappa / (eta * c * c)
        let rg = g * m / (c * c)
        let r = 20.0
        let jr = 1.0 - (KK.isco(a: a) / r).squareRoot()
        let h = 3.0 * kappa * mdot * jr / (8.0 * Double.pi * c)
        let om = (g * m / pow(r * rg, 3)).squareRoot()
        let sigma = mdot * jr / (3.0 * Double.pi * alpha * h * h * om)
        let tau = kappa * sigma / 2.0
        let mine = KK.ssOpticalDepth(r, a: a, mdotEdd: mdotE, alpha: alpha, j: 0.0)

        XCTAssert(abs(mine / tau - 1.0) < 1e-3, "\(mine) vs \(tau)")
        let hr = KK.ssThickness(r, a: a, mdotEdd: mdotE, j: 0.0)

        XCTAssert(abs(hr / (h / (r * rg)) - 1.0) < 1e-3)

        // Thicker and more transparent as the rate rises; finite at the edge with a torque.
        XCTAssert(KK.ssOpticalDepth(r, a: a, mdotEdd: 0.3, alpha: alpha, j: 0.0) < mine)
        XCTAssert(KK.ssOpticalDepth(KK.isco(a: a), a: a, mdotEdd: 0.1, alpha: alpha, j: 0.1).isFinite)
    }

    /// A static observer in Schwarzschild feels a radial stretch 2M/r³ and a
    /// transverse squeeze M/r³ (E has eigenvalues −2M/r³, M/r³, M/r³), in both charts.
    func testSchwarzschildTidalEigenvalues() {
        for sig in [1.0, -1.0] {
            for r in [3.0, 6.0, 20.0] {
                let x = KV3(r * 0.6, r * 0.0, r * 0.8)
                let g = KK.metricS(x, a: 0.0, sig: sig)

                // Static observer: u ∝ ∂_T.
                var u = KV4(1.0, 0.0, 0.0, 0.0)

                u /= (-KK.dot(g, u, u)).squareRoot()

                let e = kerrTriad(g, u)
                let ev = KK.sym3Eigenvalues(KK.tidalTensorS(x, u: u, e: e, a: 0.0, sig: sig))
                let m3 = 1.0 / pow(r, 3)

                // Second differences of the metric: good to 10⁻³, ample for a readout.
                XCTAssert(abs(ev[0] / (-2.0 * m3) - 1.0) < 1e-3, "sig \(sig) r \(r): \(ev)")
                XCTAssert(abs(ev[1] / m3 - 1.0) < 1e-3 && abs(ev[2] / m3 - 1.0) < 1e-3, "\(ev)")
            }
        }
    }

    /// Geodetic precession: a gyroscope on a circular orbit at r = 6M in
    /// Schwarzschild turns, after one orbit, by 2π(1 − √(1 − 3M/r)) = 105.44°
    /// relative to the radial direction, prograde (de Sitter 1916).
    func testGyroscopePrecessesByTheGeodeticAngle() {
        let (r, sig, a) = (6.0, 1.0, 0.0)
        let om = pow(r, -1.5)
        let ut = 1.0 / (1.0 - 3.0 / r).squareRoot()
        var x = KV3(r, 0.0, 0.0)
        let u0 = KV4(ut, 0.0, om * r * ut, 0.0)
        var (pt, p) = KK.lowerS(x, u0, a: a, sig: sig)

        _ = pt

        // Gyroscope along the radial direction (orthogonal to u: u has no radial part).
        var v = KV4(0.0, 1.0, 0.0, 0.0)
        let period = 2.0 * Double.pi / om // coordinate time
        let n = 20000
        var t = 0.0
        let h = period / ut / Double(n) * 1.0

        while t < period - 1e-9 {
            let step = min(h, (period - t) / abs(KK.geodesicRHSS(x, p, pt: pt, a: a, sig: sig).dt))
            let (a1, b1, t1) = KK.geodesicRHSS(x, p, pt: pt, a: a, sig: sig)
            let (a2, b2, t2) = KK.geodesicRHSS(x + 0.5 * step * a1, p + 0.5 * step * b1, pt: pt, a: a, sig: sig)
            let (a3, b3, t3) = KK.geodesicRHSS(x + 0.5 * step * a2, p + 0.5 * step * b2, pt: pt, a: a, sig: sig)
            let (a4, b4, t4) = KK.geodesicRHSS(x + step * a3, p + step * b3, pt: pt, a: a, sig: sig)
            let dxs = step / 6.0 * (a1 + 2.0 * a2 + 2.0 * a3 + a4)
            let dx = KV4(step / 6.0 * (t1 + 2.0 * t2 + 2.0 * t3 + t4), dxs.x, dxs.y, dxs.z)

            p += step / 6.0 * (b1 + 2.0 * b2 + 2.0 * b3 + b4)
            v = KK.transportS(x, dx: dx, v: v, a: a, sig: sig)
            x += dxs
            t += dx[0]
        }

        // Back at φ = 2π (to the step's accuracy): angle of v from the radial
        // direction in the comoving orthonormal frame, measured towards the motion.
        let phi = atan2(x.y, x.x)
        let g = KK.metricS(x, a: a, sig: sig)
        let (dxu, _, rate) = KK.geodesicRHSS(x, p, pt: pt, a: a, sig: sig)
        var u = KV4(rate, dxu.x, dxu.y, dxu.z)

        u /= (-KK.dot(g, u, u)).squareRoot()

        func ortho(_ w0: KV4, _ prev: [KV4]) -> KV4 {
            var w = w0
            w += KK.dot(g, w, u) * u
            for e in prev { w -= KK.dot(g, w, e) * e }

            return w / KK.dot(g, w, w).squareRoot()
        }

        let eRad = ortho(KV4(0.0, cos(phi), sin(phi), 0.0), [])
        let eTan = ortho(KV4(0.0, -sin(phi), cos(phi), 0.0), [eRad])
        let turn = atan2(KK.dot(g, v, eTan), KK.dot(g, v, eRad)) * 180.0 / Double.pi
        let want = -360.0 * (1.0 - 3.0 / r).squareRoot() // the gyroscope lags the radius vector
        var lag = (turn - want).truncatingRemainder(dividingBy: 360.0)
        if lag < 0 { lag += 360.0 }

        lag = min(lag, 360.0 - lag)
        print(String(format: "turned %.2f° relative to the radius; expected %.2f° (mod 360)", turn, want))
        XCTAssert(lag < 0.5, "\(turn) vs \(want)")
    }

    func testTorqueMakesTheEdgeShineAndPlungeIsContinuous() {
        for a in [0.0, 0.9, 0.998] {
            torqueAndPlungeCheck(a: a, q: 0)
        }
    }

    private func torqueAndPlungeCheck(a: Double, q: Double) {
        let ri = KK.isco(a: a, q: q)

        XCTAssert(KK.diskFlux(ri * 1.0001, a: a, q: q, j: 0.0) < 1e-5)
        XCTAssert(KK.diskFlux(ri * 1.0001, a: a, q: q, j: 0.1) > 1e-4)
        XCTAssert(abs(KK.plungeTemperature(ri * 0.9999, a: a, q: q) - 1.0) < 0.02)

        // Monotonic fall towards the horizon.
        let rh = KK.horizon(a: a, q: q)
        var last = 1.0

        for k in 1..<50 {
            let r = ri - (ri - rh) * Double(k) / 50.0
            let t = KK.plungeTemperature(r, a: a, q: q)

            XCTAssert(t <= last + 1e-12 && t > 0.0, "a \(a) q \(q) r \(r): \(t)")
            last = t
        }
    }

    func testSchwarzschildCriticalImpactParameter() {
        // b_c = 3√3 M (Synge 1966).
        let bc = 27.0.squareRoot()

        for (b, fate) in [(bc - 0.01, KerrFate.captured), (bc + 0.01, KerrFate.escaped)] {
            let (f, h) = kerrShoot(KV3(-400.0, b, 0.0), KV3(1.0, 0.0, 0.0), 0.0)

            XCTAssertEqual(f, fate, "b = \(b)")
            XCTAssert(h < 1e-7, "H drift \(h)")
        }
    }

    func testKerrEquatorialCriticalImpactParameters() {
        // ξ = -(r³ - 3r² + a² r + a²) / (a (r - 1)) on the circular photon orbits (Bardeen 1973).
        let a = 0.9
        func xi(_ r: Double) -> Double { -(r * r * r - 3.0 * r * r + a * a * r + a * a) / (a * (r - 1.0)) }

        let pro = xi(KK.photonOrbit(a: a, prograde: true)) // ≈ +2.845
        let retro = xi(KK.photonOrbit(a: a, prograde: false)) // ≈ -6.833

        XCTAssert(abs(pro - 2.8447) < 2e-3 && abs(retro + 6.8327) < 2e-3, "\(pro) \(retro)")

        // A photon travelling in +x at y = -b has L_z = +b: prograde for a > 0.
        // At finite launch distance the asymptotic impact parameter is b(1 + O(1/R²)) — negligible at R = 2000.
        let cases: [(Double, KerrFate)] = [
            (-(pro - 0.01), .captured),
            (-(pro + 0.01), .escaped),
            (-(retro + 0.01), .captured),
            (-(retro - 0.01), .escaped),
        ]

        for (y, fate) in cases {
            let (f, h) = kerrShoot(KV3(-2000.0, y, 0.0), KV3(1.0, 0.0, 0.0), a)

            XCTAssertEqual(f, fate, "y = \(y)")
            XCTAssert(h < 1e-7, "H drift \(h)")
        }
    }

    func testHamiltonianAndCarterConstantAreConservedOffAxis() {
        conservationCheck(a: 0.95, q: 0)
    }

    /// Carter constant via Boyer–Lindquist components: Q = p_θ² + cos²θ (L²/sin²θ − a² E²)
    /// (null geodesics; the same form for Kerr–Newman).
    private func conservationCheck(a: Double, q: Double) {
        let x0 = KV3(-30.0, 4.0, 9.0)

        // Build a null covector from a generic direction.
        let (pt, p0) = kerrNullCovector(x0, KV3(0.98, -0.08, -0.18), a, q)
        var p = p0
        var x = x0

        func carter(_ x: KV3, _ p: KV3) -> Double {
            let r = KK.ksR(x, a: a)
            let cs = x.z / r
            let sn = (1.0 - cs * cs).squareRoot()
            let lz = x.x * p.y - x.y * p.x

            // ∂x/∂θ at fixed r, φ̃: x + i y = (r - i a) e^{iφ̃} sinθ, z = r cosθ
            let (cx, cy) = (x.x / sn, x.y / sn)
            let pth = cs * (cx * p.x + cy * p.y) - r * sn * p.z

            return pth * pth + cs * cs * (lz * lz / (sn * sn) - a * a * pt * pt)
        }

        let q0 = carter(x, p)
        let lz0 = x.x * p.y - x.y * p.x
        var rmin = Double.greatestFiniteMagnitude
        var worst = 0.0

        for _ in 0..<60_000 {
            let r = KK.ksR(x, a: a)
            rmin = min(rmin, r)
            if r > 60.0 || r < KK.horizon(a: a, q: q) { break }

            kerrRK4(&x, &p, pt, a, q, 0.004 * r)
            worst = max(worst, abs(KK.hamiltonian(x, p, pt: pt, a: a, q: q)))
        }

        XCTAssert(worst < 1e-7, "H drift \(worst)")
        XCTAssert(rmin < 12.0, "ray should pass close to the hole, rmin = \(rmin)")

        let q1 = carter(x, p)
        let lz1 = x.x * p.y - x.y * p.x

        XCTAssert(abs(q1 - q0) / abs(q0) < 1e-6, "Carter constant drift: \(q0) -> \(q1)")
        XCTAssert(abs(lz1 - lz0) < 1e-7, "L_z drift: \(lz0) -> \(lz1)")
    }

    func testReferenceFrameIsOrthonormalEverywhereOutsideTheHorizon() {
        for a in [0.0, 0.5, 0.998] {
            frameCheck(a: a, q: 0)
        }
    }

    private func frameCheck(a: Double, q: Double) {
        let rh = KK.horizon(a: a, q: q)

        for x in [KV3(30.0, 0.0, 1.0), KV3(0.0, 2.2, 0.3), KV3(rh + 0.05, 0.3, 0.0), KV3(0.4, 0.2, rh + 0.1), KV3(1.3, -0.9, 0.2)] {
            if KK.ksR(x, a: a) < rh + 0.03 { continue }

            let fr = KK.referenceFrame(x, a: a, q: q)
            let g = KK.metric(x, a: -a, q: q)
            let legs = [fr.u, fr.e[0], fr.e[1], fr.e[2]]

            for i in 0..<4 {
                for j in 0..<4 {
                    let want = i != j ? 0.0 : (i == 0 ? -1.0 : 1.0)
                    XCTAssert(abs(KK.dot(g, legs[i], legs[j]) - want) < 1e-9, "a=\(a) q=\(q) x=\(x) (\(i),\(j))")
                }
            }

            XCTAssert(fr.u[0] > 0.0)
        }
    }

    func testOrbitRadiiMatchBardeenPressTeukolsky() {
        XCTAssert(abs(KK.isco(a: 0.0) - 6.0) < 1e-12)
        XCTAssert(abs(KK.isco(a: 1.0) - 1.0) < 1e-9)
        XCTAssert(abs(KK.isco(a: 0.998) - 1.2370) < 1e-3)
        XCTAssert(abs(KK.photonOrbit(a: 0.0, prograde: true) - 3.0) < 1e-12)
        XCTAssert(abs(KK.photonOrbit(a: 1.0, prograde: false) - 4.0) < 1e-12)
    }

    /// A disk counter-rotating with a maximal hole: ISCO at 9 M with E = √(25/27)
    /// (efficiency 3.8%), and the retrograde equatorial photon orbit at 4 M with
    /// critical impact parameter 7 M (prograde: 1 M and 2 M) (BPT 1972; Bardeen 1973).
    func testRetrogradeOrbits() {
        var a = -0.999_999_9

        XCTAssert(abs(KK.isco(a: a) - 9.0) < 1e-3, "\(KK.isco(a: a))")
        XCTAssert(abs(KK.circularEL(KK.isco(a: a), a: a).e - (25.0 / 27.0).squareRoot()) < 1e-5)
        XCTAssert(abs(KK.efficiency(a: a, j: 0.0) - (1.0 - (25.0 / 27.0).squareRoot())) < 1e-5)

        // Equatorial impact parameter ξ = L/E of the circular photon orbits at a = 1.
        func xi(_ r: Double, _ a: Double) -> Double { (r * r * (3.0 - r) - a * a * (r + 1.0)) / (a * (r - 1.0)) }
        a = 0.999_999_9
        XCTAssert(abs(KK.photonOrbit(a: a, prograde: false) - 4.0) < 1e-6 && abs(xi(4.0, 1.0) + 7.0) < 1e-12)

        // Bardeen's curve: at 90° its horizontal extent runs from −7 M... to 2 M
        // (α = −ξ), and flipping the spin mirrors it.
        let c = KK.criticalCurve(a: a, thetaO: Double.pi / 2, n: 2000)
        let (lo, hi) = (c.map { $0.x }.min()!, c.map { $0.x }.max()!)

        XCTAssert(abs(lo + 2.0) < 0.05 && abs(hi - 7.0) < 1e-3, "\(lo) \(hi)")

        let m = KK.criticalCurve(a: -a, thetaO: Double.pi / 2, n: 2000)
        let (lo2, hi2) = (m.map { $0.x }.min()!, m.map { $0.x }.max()!)

        XCTAssert(abs(lo2 + hi) < 1e-6 && abs(hi2 + lo) < 1e-6)

        // Flux: a retrograde disk starts at its ISCO and peaks lower than a prograde one.
        XCTAssertEqual(KK.pageThorneFlux(0.99 * KK.isco(a: -0.9), a: -0.9), 0.0)

        func peak(_ a: Double) -> Double {
            (1..<4000).map { k in KK.pageThorneFlux(KK.isco(a: a) * (1.0 + 0.002 * Double(k)), a: a) }.max()!
        }

        XCTAssert(peak(-0.9) < 0.5 * peak(0.0), "\(peak(-0.9)) \(peak(0.0))")
    }

    func testIscoEnergyMatchesKnownEfficiencies() {
        // Binding energy at the ISCO: 1 - sqrt(8/9) = 5.72% (a = 0), 1 - 1/sqrt(3) = 42.3% (a = 1).
        XCTAssert(abs(KK.circularEL(6.0, a: 0.0).e - (8.0 / 9.0).squareRoot()) < 1e-12)
        XCTAssert(abs(KK.circularEL(6.0, a: 0.0).l - 12.0.squareRoot()) < 1e-12)

        let a = 0.999_999
        XCTAssert(abs(KK.circularEL(KK.isco(a: a), a: a).e - 1.0 / 3.0.squareRoot()) < 2e-2)
    }

    func testPageThorneFluxLimits() {
        // Newtonian limit F -> 3 Mdot / (8 π r³).
        let rn = 1.0e6
        let newton = 3.0 / (8.0 * Double.pi * pow(rn, 3))

        XCTAssert(abs(KK.pageThorneFlux(rn, a: 0.3) / newton - 1.0) < 5e-3)

        // Schwarzschild flux peaks at r ≈ 9.55 M.
        var best = (0.0, 0.0)
        var r = 6.0

        while r < 20.0 {
            let f = KK.pageThorneFlux(r, a: 0.0)
            XCTAssert(f >= 0.0)
            if f > best.1 { best = (r, f) }

            r += 0.005
        }

        XCTAssert(abs(best.0 - 9.55) < 0.05, "peak at \(best.0)")
        XCTAssertEqual(KK.pageThorneFlux(KK.isco(a: 0.7), a: 0.7), 0.0)
    }

    /// Horizon thermodynamics: the Smarr formula M = 2Ω_H J + κA/4π, the first law
    /// at fixed mass (κ/8π dA = −Ω_H dJ), Schwarzschild κ = 1/4M, extremal κ = 0, and
    /// the Hawking temperature of one solar mass, 6.17 × 10⁻⁸ KK.
    func testHorizonThermodynamics() {
        let pi = Double.pi

        for a in [0.0, 0.3, 0.7, 0.9, 0.998, -0.6] {
            let k = KK.surfaceGravity(a: a).outer
            let smarr = 2.0 * KK.horizonOmega(a: a) * a + k * KK.horizonArea(a: a) / (4.0 * pi)

            XCTAssert(abs(smarr - 1.0) < 1e-12, "Smarr at a \(a): \(smarr)")

            let h = 1e-6
            let da = (KK.horizonArea(a: a + h) - KK.horizonArea(a: a - h)) / (2.0 * h)
            let first = k / (8.0 * pi) * da + KK.horizonOmega(a: a)

            // Central difference: O(h²) error, largest near extremality where A(a) bends sharply.
            XCTAssert(abs(first) < 1e-7, "first law at a \(a): \(first)")
        }

        XCTAssert(abs(KK.surfaceGravity(a: 0.0).outer - 0.25) < 1e-15)
        XCTAssert(abs(KK.surfaceGravity(a: 1.0).outer) < 1e-15 && abs(KK.surfaceGravity(a: 1.0).inner) < 1e-15)

        let t = KK.hawkingKelvin(a: 0.0, massSolar: 1.0)
        XCTAssert(abs(t / 6.17e-8 - 1.0) < 2e-3, "\(t)")
    }

    // MARK: Kerr–Newman

    /// r± = 1 ± √(1 − a² − q²): roots of Δ, with r₊ + r₋ = 2 and r₊ r₋ = a² + q²; extremal
    /// when a² + q² = 1; and the KS metric is null-degenerate there (g^{rr} ∝ Δ).
    func testKNHorizonRadii() {
        for (a, q) in [(0.0, 0.5), (0.7, 0.5), (-0.6, 0.8), (0.3, 0.9), (0.0, 1.0), (0.6, 0.8)] {
            let (rp, rm) = (KK.horizon(a: a, q: q), KK.innerHorizon(a: a, q: q))

            XCTAssertEqual(rp, 1.0 + (max(0, 1.0 - a * a - q * q)).squareRoot(), accuracy: 1e-15)
            XCTAssertEqual(rp + rm, 2.0, accuracy: 1e-14)
            XCTAssertEqual(rp * rm, a * a + q * q, accuracy: 1e-14)
            for r in [rp, rm] { XCTAssertEqual(r * r - 2.0 * r + a * a + q * q, 0.0, accuracy: 1e-14) }

            // The horizon is a null surface: g^{μν} ∂_μ r ∂_ν r = Δ/Σ = 0 there.
            let x = KK.position(r: rp, theta: 1.0, a: a)
            let gi = KK.inverseS(x, a: a, q: q, sig: 1.0)
            let h = 1e-6
            var dr = KV4.zero

            for i in 0..<3 {
                var (xp, xm) = (x, x)

                xp[i] += h
                xm[i] -= h
                dr[i + 1] = (KK.ksR(xp, a: a) - KK.ksR(xm, a: a)) / (2.0 * h)
            }

            XCTAssertEqual(KK.dot(gi, dr, dr), 0.0, accuracy: 1e-8, "a \(a) q \(q)")
        }

        XCTAssertEqual(KK.horizon(a: 0.6, q: 0.8), 1.0, accuracy: 1e-12)
        XCTAssertEqual(KK.surfaceGravity(a: 0.6, q: 0.8).outer, 0.0, accuracy: 1e-12)
    }

    /// Reissner–Nordström (a = 0): photon sphere r = (3 + √(9 − 8q²))/2 for both senses, and
    /// critical impact parameter b = r²/√(r² − 2r + q²), against the general critical-curve
    /// code (at a = 1e-4, where it does not take the a ≈ 0 shortcut) and the shortcut.
    func testRNPhotonSphereAndCriticalImpactParameter() {
        for q in [0.3, 0.5, 0.8, 0.95, 1.0] {
            let r = (3.0 + (9.0 - 8.0 * q * q).squareRoot()) / 2.0

            XCTAssertEqual(KK.photonOrbit(a: 0.0, q: q, prograde: true), r, accuracy: 1e-12)
            XCTAssertEqual(KK.photonOrbit(a: 0.0, q: q, prograde: false), r, accuracy: 1e-12)

            let b = r * r / (r * r - 2.0 * r + q * q).squareRoot()
            let circle = KK.criticalCurve(a: 0.0, q: q, thetaO: 1.0, n: 64)
            for p in circle { XCTAssertEqual((p * p).sum().squareRoot(), b, accuracy: 1e-12) }

            // (a² + q² must stay ≤ 1; n large so the sampled top of the curve is its maximum.)
            for theta in [Double.pi / 2, 1.0] where q < 1.0 {
                let c = KK.criticalCurve(a: 1e-4, q: q, thetaO: theta, n: 20_000)
                let (lo, hi) = (c.map { $0.x }.min()!, c.map { $0.x }.max()!)
                let top = c.map { $0.y }.max()!

                XCTAssertEqual(0.5 * (hi - lo), b, accuracy: 1e-5, "q \(q) θ \(theta)")
                XCTAssertEqual(top, b, accuracy: 1e-5, "q \(q) θ \(theta)")
            }
        }
    }

    /// The same b_c by shooting photons through the generalised geodesic equations.
    func testRNCriticalImpactParameterByRayShooting() {
        let q = 0.8
        let r = (3.0 + (9.0 - 8.0 * q * q).squareRoot()) / 2.0
        let bc = r * r / (r * r - 2.0 * r + q * q).squareRoot()

        for (b, fate) in [(bc - 0.01, KerrFate.captured), (bc + 0.01, KerrFate.escaped)] {
            let (f, h) = kerrShoot(KV3(-400.0, b, 0.0), KV3(1.0, 0.0, 0.0), 0.0, q)

            XCTAssertEqual(f, fate, "b = \(b)")
            XCTAssert(h < 1e-7, "H drift \(h)")
        }
    }

    /// Reissner–Nordström ISCO: the largest root of r³ − 6r² + 9q²r − 4q⁴ = 0 (found here by
    /// Newton from r = 10), 4M at extremality.
    func testRNIsco() {
        for q in [0.1, 0.3, 0.5, 0.8, 0.95, 1.0] {
            let q2 = q * q
            var r = 10.0

            for _ in 0..<100 {
                let f = ((r - 6.0) * r + 9.0 * q2) * r - 4.0 * q2 * q2
                let d = (3.0 * r - 12.0) * r + 9.0 * q2

                r -= f / d
            }

            XCTAssertEqual(KK.isco(a: 0.0, q: q), r, accuracy: 1e-10, "q \(q)")
        }

        XCTAssertEqual(KK.isco(a: 0.0, q: 1.0), 4.0, accuracy: 1e-10)
    }

    /// The Kerr–Newman ISCO is where the circular-orbit energy is least (dE/dr = 0), with
    /// stable orbits (E rising) outside; and the q → 0 limit is BPT's closed form.
    func testKNIscoIsTheEnergyMinimum() {
        for (a, q) in [(0.5, 0.5), (0.7, 0.5), (-0.7, 0.5), (0.9, 0.3), (-0.95, 0.2), (0.2, 0.9)] {
            let ri = KK.isco(a: a, q: q)
            let h = 1e-5 * ri
            let de = (KK.circularEL(ri + h, a: a, q: q).e - KK.circularEL(ri - h, a: a, q: q).e) / (2.0 * h)

            XCTAssert(abs(de) < 1e-8, "a \(a) q \(q): dE/dr = \(de) at \(ri)")
            XCTAssert(KK.circularEL(1.1 * ri, a: a, q: q).e > KK.circularEL(ri, a: a, q: q).e)
            XCTAssert(KK.circularEL(0.97 * ri, a: a, q: q).e > KK.circularEL(ri, a: a, q: q).e || 0.97 * ri < KK.photonOrbit(a: a, q: q, prograde: true))

            // dE = Ω dL along the circular orbits.
            let dl = (KK.circularEL(2 * ri + h, a: a, q: q).l - KK.circularEL(2 * ri - h, a: a, q: q).l) / (2.0 * h)
            let de2 = (KK.circularEL(2 * ri + h, a: a, q: q).e - KK.circularEL(2 * ri - h, a: a, q: q).e) / (2.0 * h)

            XCTAssertEqual(de2, KK.keplerOmega(2 * ri, a: a, q: q) * dl, accuracy: 1e-9)
        }

        for a in [-0.99, -0.5, 0.0, 0.5, 0.9, 0.99] {
            XCTAssertEqual(KK.isco(a: a, q: 1e-7), KK.isco(a: a), accuracy: 1e-9, "a \(a)")

            for pro in [true, false] {
                XCTAssertEqual(KK.photonOrbit(a: a, q: 1e-7, prograde: pro), KK.photonOrbit(a: a, prograde: pro), accuracy: 1e-9)
            }
        }
    }

    /// E, L and Ω of the Kerr–Newman circular orbits against the Boyer–Lindquist metric:
    /// Ω solves g_tt,r + 2Ω g_tφ,r + Ω² g_φφ,r = 0, and E = −(g_tt + Ω g_tφ) u^t,
    /// L = (g_tφ + Ω g_φφ) u^t; and the photon orbit is where u^t diverges.
    func testKNCircularOrbitsFromTheMetric() {
        for (a, q) in [(0.0, 0.6), (0.7, 0.5), (-0.7, 0.5), (0.3, 0.9)] {
            func gtt(_ r: Double) -> Double { -(1.0 - (2.0 * r - q * q) / (r * r)) }
            func gtp(_ r: Double) -> Double { -a * (2.0 * r - q * q) / (r * r) }
            func gpp(_ r: Double) -> Double { r * r + a * a + a * a * (2.0 * r - q * q) / (r * r) }

            for r in [KK.isco(a: a, q: q), 8.0, 30.0] {
                let om = KK.keplerOmega(r, a: a, q: q)
                let h = 1e-5 * r
                func d(_ f: (Double) -> Double) -> Double { (f(r + h) - f(r - h)) / (2.0 * h) }
                let cond = d(gtt) + 2.0 * om * d(gtp) + om * om * d(gpp)
                XCTAssert(abs(cond) < 1e-9, "a \(a) q \(q) r \(r): \(cond)")

                let ut = 1.0 / (-(gtt(r) + 2.0 * om * gtp(r) + om * om * gpp(r))).squareRoot()
                let (e, l) = KK.circularEL(r, a: a, q: q)

                XCTAssertEqual(e, -(gtt(r) + om * gtp(r)) * ut, accuracy: 1e-12)
                XCTAssertEqual(l, (gtp(r) + om * gpp(r)) * ut, accuracy: 1e-11)
                XCTAssertEqual(KK.circularOmega(r, a: a, q: q).dOmega,
                               (KK.keplerOmega(r + h, a: a, q: q) - KK.keplerOmega(r - h, a: a, q: q)) / (2.0 * h), accuracy: 1e-10)
            }

            let rph = KK.photonOrbit(a: a, q: q, prograde: true)
            let om = KK.keplerOmega(rph, a: a, q: q)

            XCTAssertEqual(gtt(rph) + 2.0 * om * gtp(rph) + om * om * gpp(rph), 0.0, accuracy: 1e-10)
        }
    }

    /// Spherical photon orbits of Kerr–Newman: R(r) and R'(r) vanish with Bardeen's ξ, η, and
    /// the curve is mirrored by flipping the spin.
    func testKNCriticalCurveFromTheRadialPotential() {
        let (a, q) = (0.6, 0.5)
        let (r1, r2) = (KK.photonOrbit(a: a, q: q, prograde: true), KK.photonOrbit(a: a, q: q, prograde: false))

        for k in 0...10 {
            let r = r1 + (r2 - r1) * Double(k) / 10.0
            let xi = (r * r * (3.0 - r) - a * a * (r + 1.0) - 2.0 * q * q * r) / (a * (r - 1.0))
            let p = r * r - 3.0 * r + 2.0 * q * q
            let eta = r * r * (4.0 * a * a * (r - q * q) - p * p) / (a * a * (r - 1.0) * (r - 1.0))

            func rr(_ s: Double) -> Double {
                let big = s * s + a * a - a * xi
                return big * big - (s * s - 2.0 * s + a * a + q * q) * (eta + (xi - a) * (xi - a))
            }

            let h = 1e-5

            XCTAssertEqual(rr(r), 0.0, accuracy: 1e-10)
            XCTAssertEqual((rr(r + h) - rr(r - h)) / (2.0 * h), 0.0, accuracy: 1e-7)
        }

        // Equatorial view: α spans −ξ at the two equatorial photon orbits.
        let c = KK.criticalCurve(a: a, q: q, thetaO: Double.pi / 2, n: 2000)
        func xi(_ r: Double) -> Double { (r * r * (3.0 - r) - a * a * (r + 1.0) - 2.0 * q * q * r) / (a * (r - 1.0)) }
        let (lo, hi) = (c.map { $0.x }.min()!, c.map { $0.x }.max()!)

        XCTAssertEqual(lo, -xi(r1), accuracy: 1e-3)
        XCTAssertEqual(hi, -xi(r2), accuracy: 1e-3)

        let m = KK.criticalCurve(a: -a, q: q, thetaO: Double.pi / 2, n: 2000)

        XCTAssertEqual(m.map { $0.x }.min()!, -hi, accuracy: 1e-9)
        XCTAssertEqual(m.map { $0.x }.max()!, -lo, accuracy: 1e-9)
    }

    /// H, L_z and Carter's constant along a photon in Kerr–Newman, a = 0.7, q = 0.5.
    func testKNHamiltonianLzAndCarterConstantAreConserved() {
        conservationCheck(a: 0.7, q: 0.5)
    }

    /// The generalised RHS is Hamilton's equations: compare with finite differences of H.
    func testKNGeodesicRHSIsHamiltonsEquations() {
        let (a, q) = (0.7, 0.5)

        for sig in [1.0, -1.0] {
            let x = KV3(1.3, -2.1, 0.9)
            let p = KV3(0.3, -0.7, 0.2)
            let pt = -0.9

            func ham(_ x: KV3, _ p: KV3, _ pt: Double = -0.9) -> Double {
                let gi = KK.inverseS(x, a: a, q: q, sig: sig)
                let pp = KV4(pt, p.x, p.y, p.z)

                return 0.5 * KK.dot(gi, pp, pp)
            }

            let (dx, dp, dt) = KK.geodesicRHSS(x, p, pt: pt, a: a, q: q, sig: sig)
            let h = 1e-6

            for i in 0..<3 {
                var (xp, xm, pp, pm) = (x, x, p, p)

                xp[i] += h
                xm[i] -= h
                pp[i] += h
                pm[i] -= h
                XCTAssertEqual(dx[i], (ham(x, pp) - ham(x, pm)) / (2.0 * h), accuracy: 1e-8)
                XCTAssertEqual(dp[i], -(ham(xp, p) - ham(xm, p)) / (2.0 * h), accuracy: 1e-8)
            }

            let ht = (ham(x, p, pt + h) - ham(x, p, pt - h)) / (2.0 * h)
            XCTAssertEqual(dt, ht, accuracy: 1e-8)
        }
    }

    /// The hovering observer's tetrad is orthonormal in Kerr–Newman too.
    func testKNReferenceFrameIsOrthonormal() {
        for (a, q) in [(0.0, 0.8), (0.5, 0.5), (0.7, 0.7), (-0.6, 0.6)] {
            frameCheck(a: a, q: q)
        }
    }

    /// Reissner–Nordström static observer: E has eigenvalues −2M/r³ + 3q²/r⁴ (radial) and
    /// M/r³ − q²/r⁴ (twice), in both charts.
    func testRNTidalEigenvalues() {
        let q = 0.6

        for sig in [1.0, -1.0] {
            for r in [3.0, 6.0, 20.0] {
                let x = KV3(r * 0.6, 0.0, r * 0.8)
                let g = KK.metricS(x, a: 0.0, q: q, sig: sig)
                var u = KV4(1.0, 0.0, 0.0, 0.0)

                u /= (-KK.dot(g, u, u)).squareRoot()

                let ev = KK.sym3Eigenvalues(KK.tidalTensorS(x, u: u, e: kerrTriad(g, u), a: 0.0, q: q, sig: sig))
                let rad = -2.0 / pow(r, 3) + 3.0 * q * q / pow(r, 4)
                let tr = 1.0 / pow(r, 3) - q * q / pow(r, 4)

                XCTAssert(abs(ev[0] / rad - 1.0) < 1e-3, "sig \(sig) r \(r): \(ev)")
                XCTAssert(abs(ev[1] / tr - 1.0) < 1e-3 && abs(ev[2] / tr - 1.0) < 1e-3, "\(ev)")
            }
        }
    }

    /// Kerr–Newman horizon thermodynamics: Smarr M = 2Ω_H J + κA/4π + Φ_H Q, and the
    /// first law at fixed mass, κ/8π dA + Ω_H dJ + Φ_H dQ = 0, in both J and Q.
    func testKNSmarrAndFirstLaw() {
        let pi = Double.pi

        for (a, q) in [(0.0, 0.5), (0.7, 0.5), (-0.6, 0.6), (0.3, 0.9), (0.9, 0.2), (0.0, 0.99)] {
            let k = KK.surfaceGravity(a: a, q: q).outer
            let smarr = 2.0 * KK.horizonOmega(a: a, q: q) * a + k * KK.horizonArea(a: a, q: q) / (4.0 * pi)
                + KK.horizonPotential(a: a, q: q) * q

            XCTAssert(abs(smarr - 1.0) < 1e-10, "Smarr at a \(a) q \(q): \(smarr)")

            let h = 1e-6
            let dA = (KK.horizonArea(a: a + h, q: q) - KK.horizonArea(a: a - h, q: q)) / (2.0 * h)

            XCTAssert(abs(k / (8.0 * pi) * dA + KK.horizonOmega(a: a, q: q)) < 1e-7)
            let dQ = (KK.horizonArea(a: a, q: q + h) - KK.horizonArea(a: a, q: q - h)) / (2.0 * h)
            XCTAssert(abs(k / (8.0 * pi) * dQ + KK.horizonPotential(a: a, q: q)) < 1e-7, "a \(a) q \(q)")
        }
    }

    /// The general-formula flux (used for q ≠ 0) against Page & Thorne's closed form as
    /// q → 0, and against the conservation-law integral done directly at q = 0.6.
    func testKNPageThorneFlux() {
        for a in [-0.998, -0.5, 0.0, 0.5, 0.9, 0.998] {
            let ri = KK.isco(a: a)

            for r in [1.001 * ri, 1.05 * ri, 1.5 * ri, 3.0 * ri, 10.0 * ri, 1e4 * ri] {
                let pt = KK.pageThorneFlux(r, a: a)
                let kn = KK.pageThorneFlux(r, a: a, q: 1e-7)

                XCTAssert(abs(kn / pt - 1.0) < 1e-5, "a \(a) r \(r): \(kn) vs \(pt)")
            }
        }

        for (a, q) in [(0.5, 0.6), (-0.5, 0.6), (0.0, 0.9)] {
            let ri = KK.isco(a: a, q: q)
            XCTAssertEqual(KK.pageThorneFlux(ri, a: a, q: q), 0.0)

            for r in [1.05 * ri, 1.5 * ri, 3.0 * ri, 10.0 * ri] {
                let integral = kerrIntegrate(ri, r, 2000) { s in
                    let (e, l) = KK.circularEL(s, a: a, q: q)
                    let om = KK.keplerOmega(s, a: a, q: q)
                    let h = 1e-5 * s
                    let dl = (KK.circularEL(s + h, a: a, q: q).l - KK.circularEL(s - h, a: a, q: q).l) / (2.0 * h)

                    return (e - om * l) * dl
                }

                let (e, l) = KK.circularEL(r, a: a, q: q)
                let (om, dom) = KK.circularOmega(r, a: a, q: q)
                let f = -dom / (4.0 * Double.pi * r * pow(e - om * l, 2)) * integral
                let kn = KK.pageThorneFlux(r, a: a, q: q)

                XCTAssert(abs(f / kn - 1.0) < 1e-4, "a \(a) q \(q) r \(r): \(f) vs \(kn)")
            }
        }

        // Newtonian far field.
        XCTAssertEqual(KK.pageThorneFlux(1e6, a: 0.3, q: 0.5) / (3.0 / (8.0 * Double.pi * 1e18)), 1.0, accuracy: 5e-3)
    }

    /// Energy budget and torque/plunge behaviour of a Kerr–Newman disk.
    func testKNDiskLuminosityTorqueAndPlunge() {
        luminosityCheck(a: 0.5, q: 0.5, nEdge: 2_000, nRest: 6_000)
        luminosityCheck(a: -0.5, q: 0.7, nEdge: 2_000, nRest: 6_000)
        torqueAndPlungeCheck(a: 0.7, q: 0.5)
        torqueAndPlungeCheck(a: 0.0, q: 0.9)

        let t = KK.diskPeakTemperature(a: 0.7, q: 0.5, mSun: 10, mdotEdd: 0.1, j: 0.1)
        XCTAssert(t.isFinite && t > 1e6 && t < 1e8, "\(t)")
    }
}
