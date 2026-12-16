import XCTest
import KerrPhysics

/// Ported from the tests in src/polarisation.rs, with Kerr–Newman cases added.
final class PolarisationTests: XCTestCase {
    typealias V3 = Kerr.V3
    typealias V4 = Kerr.V4

    /// Boyer–Lindquist line element of Kerr–Newman (Kerr at q = 0).
    static func blNorm(_ r: Double, _ th: Double, _ a: Double, _ q: Double, _ v: V4) -> Double {
        let (s, c) = (sin(th), cos(th))
        let sg = r * r + a * a * c * c
        let del = r * r - 2.0 * r + a * a + q * q
        let m = 2.0 * r - q * q

        return -(1.0 - m / sg) * v[0] * v[0] - 2.0 * a * m * s * s / sg * v[0] * v[3] + sg / del * v[1] * v[1] + sg * v[2] * v[2]
            + (r * r + a * a + a * a * m * s * s / sg) * s * s * v[3] * v[3]
    }

    static func chartToBLCheck(q: Double) {
        for (sig, ap) in [(1.0, 0.9), (-1.0, 0.9), (1.0, -0.5)] {
            let ac = -sig * ap

            for x in [V3(2.5, -1.0, 1.2), V3(0.3, 1.1, -0.4), V3(7.0, 3.0, 2.0)] {
                if sig > 0.0 && Kerr.ksR(x, a: ac) < 2.2 {
                    continue
                }

                let g = Kerr.metricS(x, a: ac, q: q, sig: sig)

                for v in [V4(0.3, 0.2, -0.1, 0.5), V4(1.0, -0.4, 0.2, 0.1), V4(0.1, 0.9, 0.3, -0.7)] {
                    let (r, th, vb) = Polarisation.chartToBL(x, v, a: ac, q: q, sig: sig)
                    let (n1, n2) = (Kerr.dot(g, v, v), blNorm(r, th, ap, q, vb))

                    XCTAssert(abs(n1 - n2) < 1e-9 * (1.0 + abs(n1)), "q \(q) sig \(sig) x \(x): \(n1) vs \(n2)")
                }
            }
        }
    }

    /// The chart → BL map carries the Kerr–Schild metric onto Boyer–Lindquist's.
    func testChartToBLPreservesTheMetric() {
        Self.chartToBLCheck(q: 0.0)
    }

    /// The same for Kerr–Newman (spins with a² + q² ≤ 1).
    func testChartToBLPreservesTheMetricKerrNewman() {
        Self.chartToBLCheck(q: 0.4)
    }

    /// Trace photons forwards with a polarisation vector parallel-transported along
    /// them: returns the worst relative drift of κ and the worst error of the angle a
    /// distant camera sees from κ alone against the transported vector.
    static func transportCheck(ap: Double, q: Double) -> (kappa: Double, angle: Double) {
        let sig = 1.0
        let ac = -sig * ap
        var worstK = 0.0
        var worstAngle = 0.0
        let cases: [(V3, V3, V3)] = [
            (V3(6.0, 0.0, 0.5), V3(-0.3, 0.9, 0.3), V3(0.0, 0.0, 1.0)),
            (V3(-4.0, 3.0, -0.2), V3(0.8, 0.5, 0.4), V3(0.3, -0.5, 0.8)),
            (V3(3.0, -3.5, 1.0), V3(-0.9, -0.1, 0.4), V3(0.2, 0.9, 0.1)),
        ]

        for (start, dir, pol) in cases {
            // Local frame of the reference observer at the start.
            let fr = Kerr.referenceFrame(start, a: ap, q: q)
            let g = Kerr.metric(start, a: ac, q: q)
            let n = dir / (dir * dir).sum().squareRoot()
            var k = fr.u
            for i in 0..<3 { k += n[i] * fr.e[i] }

            // f: the given direction made orthogonal to n in the frame.
            let pd = (pol * n).sum()
            var f = V4.zero
            for i in 0..<3 { f += (pol[i] - pd * n[i]) * fr.e[i] }

            XCTAssert(abs(Kerr.dot(g, k, k)) < 1e-9 && abs(Kerr.dot(g, k, f)) < 1e-9)

            let k0 = Polarisation.kappaChart(start, k: k, f: f, a: ac, q: q, sig: sig)
            let (pt, pStart) = Kerr.lower(start, k, a: ac, q: q)
            var p = pStart
            var x = start
            let h = 0.005

            for _ in 0..<40000 {
                let r = Kerr.ksR(x, a: ac)

                if r > 60.0 || r < 1.6 {
                    break
                }

                let hh = h * min(r, 8.0)
                let (a1, b1, t1) = Kerr.geodesicRHSS(x, p, pt: pt, a: ac, q: q, sig: sig)
                let (a2, b2, t2) = Kerr.geodesicRHSS(x + 0.5 * hh * a1, p + 0.5 * hh * b1, pt: pt, a: ac, q: q, sig: sig)
                let (a3, b3, t3) = Kerr.geodesicRHSS(x + 0.5 * hh * a2, p + 0.5 * hh * b2, pt: pt, a: ac, q: q, sig: sig)
                let (a4, b4, t4) = Kerr.geodesicRHSS(x + hh * a3, p + hh * b3, pt: pt, a: ac, q: q, sig: sig)
                let d3 = hh / 6.0 * (a1 + 2.0 * a2 + 2.0 * a3 + a4)
                let dx = V4(hh / 6.0 * (t1 + 2.0 * t2 + 2.0 * t3 + t4), d3.x, d3.y, d3.z)

                p += hh / 6.0 * (b1 + 2.0 * b2 + 2.0 * b3 + b4)
                f = Kerr.transportS(x, dx: dx, v: f, a: ac, q: q, sig: sig)
                x += d3
            }

            let r = Kerr.ksR(x, a: ac)
            XCTAssert(r > 59.0, "ray fell in (r \(r))")

            let (dxk, _, rate) = Kerr.geodesicRHSS(x, p, pt: pt, a: ac, q: q, sig: sig)
            let kn = V4(rate, dxk.x, dxk.y, dxk.z)
            let kend = Polarisation.kappaChart(x, k: kn, f: f, a: ac, q: q, sig: sig)
            let rel = ((kend[0] - k0[0]) * (kend[0] - k0[0]) + (kend[1] - k0[1]) * (kend[1] - k0[1])).squareRoot() / hypot(k0[0], k0[1])

            worstK = max(worstK, rel)

            // Camera at the end: the reference observer's frame, screen axes ⊥ the
            // arriving direction.
            let fe = Kerr.referenceFrame(x, a: ap, q: q)
            let ge = Kerr.metric(x, a: ac, q: q)
            let nn = V3(Kerr.dot(ge, kn, fe.e[0]), Kerr.dot(ge, kn, fe.e[1]), Kerr.dot(ge, kn, fe.e[2]))
            let ne = nn / (nn * nn).sum().squareRoot()
            let up = V3(0.0, 0.0, 1.0)
            func cross(_ a: V3, _ b: V3) -> V3 { V3(a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]) }
            var s1 = cross(up, ne)
            s1 /= (s1 * s1).sum().squareRoot()
            let s2 = cross(ne, s1)
            func to4(_ s: V3) -> V4 { s[0] * fe.e[0] + s[1] * fe.e[1] + s[2] * fe.e[2] }

            let (e1, e2) = (to4(s1), to4(s2))
            let seen = atan2(Kerr.dot(ge, f, e2), Kerr.dot(ge, f, e1))
            let fromKappa = Polarisation.screenAngle(Polarisation.kappaChart(x, k: kn, f: e1, a: ac, q: q, sig: sig),
                                                     Polarisation.kappaChart(x, k: kn, f: e2, a: ac, q: q, sig: sig), emitted: k0)
            var d = remEuclid(seen - fromKappa, Double.pi)

            d = min(d, Double.pi - d)
            worstAngle = max(worstAngle, d)
        }

        return (worstK, worstAngle)
    }

    static func remEuclid(_ x: Double, _ m: Double) -> Double {
        let r = fmod(x, m)
        return r < 0 ? r + m : r
    }

    /// Trace photons forwards with a polarisation vector parallel-transported along
    /// them: κ stays constant, and the angle a distant camera sees from κ alone
    /// matches the transported vector.
    func testWalkerPenroseIsConservedAndGivesTheSeenAngle() {
        let (worstK, worstAngle) = Self.transportCheck(ap: 0.9, q: 0.0)

        print(String(format: "κ drift %.2e, angle error %.3f°", worstK, worstAngle * 180 / .pi))
        XCTAssert(worstK < 1e-4, "\(worstK)")
        XCTAssert(worstAngle * 180 / .pi < 0.1, "\(worstAngle * 180 / .pi)")
    }

    /// Kerr–Newman (a = 0.7, q = 0.5): κ = (A − iB)(r − i a cos θ) with the Kerr A, B is
    /// still conserved along a geodesic of the charged metric with f parallel-transported,
    /// and still gives the seen angle.
    func testWalkerPenroseIsConservedInKerrNewman() {
        let (worstK, worstAngle) = Self.transportCheck(ap: 0.7, q: 0.5)

        print(String(format: "Kerr–Newman: κ drift %.2e, angle error %.3f°", worstK, worstAngle * 180 / .pi))
        XCTAssert(worstK < 1e-4, "\(worstK)")
        XCTAssert(worstAngle * 180 / .pi < 0.1, "\(worstAngle * 180 / .pi)")
    }

    /// Seen face-on from far away, gas at rest at 300 M threaded by a toroidal field
    /// shows its electric vector radial, and by a radial field, tangential: the
    /// flat-space answer, E ⊥ B and ⊥ the line of sight.
    func testFaceOnFieldPatterns() {
        let (sig, ap) = (1.0, 0.5)
        let ac = -sig * ap

        // Camera 3° off the axis (exactly on it, Boyer–Lindquist θ is singular and κ
        // vanishes for every screen direction), looking down; screen axes along x, y.
        let th = 3.0 * Double.pi / 180
        let cam = V3(0.0, -3000.0 * sin(th), 3000.0 * cos(th))
        let fc = Kerr.referenceFrame(cam, a: ap)
        let gc = Kerr.metric(cam, a: ac)
        func comp(_ v: V3, _ fr: Kerr.Frame) -> V4 { v[0] * fr.e[0] + v[1] * fr.e[1] + v[2] * fr.e[2] }

        // The camera ray towards a point of the scene (aimed in straight line: the
        // bending over 300 M from a 3000 M camera moves it by a fraction of a degree),
        // with screen axes along x and y made ⊥ to it; returns κ of the two axes.
        func basis(_ target: V3) -> (SIMD2<Double>, SIMD2<Double>) {
            let d = target - cam
            let d4 = V4(0.0, d.x, d.y, d.z)
            let dz = V3(Kerr.dot(gc, fc.e[0], d4), Kerr.dot(gc, fc.e[1], d4), Kerr.dot(gc, fc.e[2], d4))
            let n = dz / (dz * dz).sum().squareRoot()
            let kc = fc.u + comp(n, fc)

            func ortho(_ s: V3) -> V3 {
                let v = s - (s * n).sum() * n
                return v / (v * v).sum().squareRoot()
            }

            let (e1, e2) = (comp(ortho(V3(1, 0, 0)), fc), comp(ortho(V3(0, 1, 0)), fc))
            return (Polarisation.kappaChart(cam, k: kc, f: e1, a: ac, sig: sig), Polarisation.kappaChart(cam, k: kc, f: e2, a: ac, sig: sig))
        }

        for (field, offset) in [("toroidal", 0.0), ("radial", 90.0)] {
            for phiDeg in [0.0, 30.0, 75.0, 120.0, 200.0, 290.0] {
                let phi = phiDeg * Double.pi / 180
                let r = 300.0
                let x = V3(r * cos(phi), r * sin(phi), 0.0)
                let fr = Kerr.referenceFrame(x, a: ap)

                // Photon leaving towards the camera, in the gas's frame.
                let gx = Kerr.metric(x, a: ac)
                let tc = cam - x
                let tc4 = V4(0.0, tc.x, tc.y, tc.z)
                let dl = V3(Kerr.dot(gx, fr.e[0], tc4), Kerr.dot(gx, fr.e[1], tc4), Kerr.dot(gx, fr.e[2], tc4))
                let k = fr.u + comp(dl / (dl * dl).sum().squareRoot(), fr)
                let b = field == "toroidal" ? V4(0.0, -sin(phi), cos(phi), 0.0) : V4(0.0, cos(phi), sin(phi), 0.0)
                let f = Polarisation.epsilon3(Polarisation.lowerChart(x, fr.u, a: ac, sig: sig),
                                              Polarisation.lowerChart(x, k, a: ac, sig: sig),
                                              Polarisation.lowerChart(x, b, a: ac, sig: sig))
                let (k1, k2) = basis(x)
                let chi = Polarisation.screenAngle(k1, k2, emitted: Polarisation.kappaChart(x, k: k, f: f, a: ac, sig: sig)) * 180 / .pi
                let want = phiDeg + offset
                var d = Self.remEuclid(chi - want, 180.0)

                d = min(d, 180.0 - d)
                XCTAssert(d < 1.5, "\(field) at φ \(phiDeg)°: EVPA \(chi)° vs \(want)°")
            }
        }
    }

    /// What a ring of gas in the plane of a hole with no spin shows at `at` on the screen, seen from `th`: the light followed back to the plane
    /// (RK4), and its direction found as the renderer finds it: E ⊥ the light and the field in the gas's frame, carried by κ. Returns
    /// where it met the plane (r, φ) and, for gas at speed beta, χ and η as RingModel has them, the tick's angle.
    private func followed(_ at: SIMD2<Double>, th: Double, beta: Double) -> (r: Double, phi: Double, tick: (_ chi: Double, _ eta: Double) -> Double) {
        let D = 1e5, g = 1 / (1 - beta * beta).squareRoot()
        let cam = V3(0, -D * sin(th), D * cos(th)), fc = Kerr.referenceFrame(cam, a: 0)
        let right = V3(1, 0, 0), up = V3(0, cos(th), sin(th))
        func comp(_ v: V3, _ fr: Kerr.Frame) -> V4 { v.x * fr.e[0] + v.y * fr.e[1] + v.z * fr.e[2] }

        /// v, a vector of the scene's axes, in the frame's
        func local(_ v: V3, _ x: V3, _ fr: Kerr.Frame) -> V3 {
            let m = Kerr.metric(x, a: 0), v4 = V4(0, v.x, v.y, v.z)
            let c = V3(Kerr.dot(m, fr.e[0], v4), Kerr.dot(m, fr.e[1], v4), Kerr.dot(m, fr.e[2], v4))
            return c / (c * c).sum().squareRoot()
        }

        // (traced back: in this chart time runs backwards, so the gas's velocity below is turned round too)
        let n = local(-cam / D + (at.x * right + at.y * up) / D, cam, fc), k0 = fc.u + comp(n, fc)
        func screen(_ s: V3) -> SIMD2<Double> {
            let l = local(s, cam, fc), e = l - (l * n).sum() * n
            return Polarisation.kappaChart(cam, k: k0, f: comp(e / (e * e).sum().squareRoot(), fc), a: 0, sig: 1)
        }

        var (pt, p) = Kerr.lower(cam, k0, a: 0), x = cam

        while x.z > 1e-9 {
            let r = Kerr.ksR(x, a: 0), v = Kerr.geodesicRHS(x, p, pt: pt, a: 0).dx
            let h = v.z < 0 ? min(0.01 * r, max(-x.z / v.z, 1e-10)) : 0.01 * r   // (short steps, the last of them onto the plane)
            let (a1, b1, _) = Kerr.geodesicRHS(x, p, pt: pt, a: 0), (a2, b2, _) = Kerr.geodesicRHS(x + 0.5 * h * a1, p + 0.5 * h * b1, pt: pt, a: 0)
            let (a3, b3, _) = Kerr.geodesicRHS(x + 0.5 * h * a2, p + 0.5 * h * b2, pt: pt, a: 0), (a4, b4, _) = Kerr.geodesicRHS(x + h * a3, p + h * b3, pt: pt, a: 0)

            x += h / 6 * (a1 + 2 * a2 + 2 * a3 + a4)
            p += h / 6 * (b1 + 2 * b2 + 2 * b3 + b4)
        }

        let here = x, fr = Kerr.referenceFrame(x, a: 0), rate = Kerr.geodesicRHS(x, p, pt: pt, a: 0), k = V4(rate.dt, rate.dx.x, rate.dx.y, rate.dx.z)
        let phi = atan2(x.y, x.x), out = local(V3(cos(phi), sin(phi), 0), x, fr), round = local(V3(-sin(phi), cos(phi), 0), x, fr)

        return (Kerr.ksR(x, a: 0), phi, { chi, eta in
            let v = -(cos(chi) * out + sin(chi) * round), b = cos(eta) * out + sin(eta) * round, along = (v * b).sum()
            let u = g * (fr.u + beta * comp(v, fr)), field = g * beta * along * fr.u + comp(b + (g - 1) * along * v, fr)
            let f = Polarisation.epsilon3(Polarisation.lowerChart(here, u, a: 0, sig: 1), Polarisation.lowerChart(here, k, a: 0, sig: 1), Polarisation.lowerChart(here, field, a: 0, sig: 1))

            return Polarisation.screenAngle(screen(right), screen(up), emitted: Polarisation.kappaChart(here, k: k, f: f, a: 0, sig: 1))
        })
    }

    /// How far apart two ticks are, degrees
    private func apart(_ a: Double, _ b: Double) -> Double { abs(Self.remEuclid(a - b + .pi / 2, .pi) - .pi / 2) * 180 / .pi }

    /// Against a published picture: the ticks of Narayan et al. 2021, figures 4 and 5
    func testTicksMatchNarayanEtAl2021() {
        let th = 20 * Double.pi / 180
        var worstR = 0.0, worstTick = 0.0, worstModel = 0.0

        for (i, at) in PublishedRing.at.enumerated() {
            let gas = followed(at, th: th, beta: 0.3)

            worstR = max(worstR, abs(gas.r - 6))

            for panel in PublishedRing.panels {
                let chi = panel.chi * .pi / 180, eta = panel.eta * .pi / 180, published = panel.ticks[i] * .pi / 180

                worstTick = max(worstTick, apart(gas.tick(chi, eta), published))
                worstModel = max(worstModel, apart(RingModel.tick(R: 6, inclination: th, beta: 0.3, chi: chi, eta: eta, phi: gas.phi).angle, published))
            }
        }

        print(String(format: "400 published ticks: radius within %.3f M, direction within %.2f° (their own equations, as RingModel has them: %.2f°)", worstR, worstTick, worstModel))
        XCTAssertLessThan(worstR, 0.05)
        XCTAssertLessThan(worstTick, 1)
        XCTAssertLessThan(worstModel, 0.2)
    }
}
