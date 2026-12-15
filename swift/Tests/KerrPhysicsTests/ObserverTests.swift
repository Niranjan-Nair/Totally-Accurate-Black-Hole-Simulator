// Ported from the tests in ../src/observer.rs (all at q = 0), plus Reissner–Nordström / Kerr–Newman checks.
import XCTest
import KerrPhysics

private typealias OV3 = Kerr.V3
private typealias OV4 = Kerr.V4

private func obsUnit(_ a: OV3) -> OV3 { a / (a * a).sum().squareRoot() }

/// Static observer at x in the physical ingoing chart (spin a, charge q): u ∝ ∂_t, and a
/// right-handed tetrad from Gram–Schmidt on the coordinate axes.
private func obsStaticState(_ x: OV3, a: Double, q: Double) -> (u: OV4, e: [OV4]) {
    let g = Kerr.metric(x, a: a, q: q)
    var u = OV4(1, 0, 0, 0)

    u *= 1.0 / (-Kerr.dot(g, u, u)).squareRoot()
    var e: [OV4] = []

    for i in 0..<3 {
        var v = OV4.zero

        v[i + 1] = 1
        v += Kerr.dot(g, v, u) * u

        for p in e { v -= Kerr.dot(g, v, p) * p }

        e.append(v / Kerr.dot(g, v, v).squareRoot())
    }

    return (u, e)
}

final class ObserverTests: XCTestCase {
    func testHoveringObserverStaysPutAndFeelsTimeDilation() {
        var o = Observer.lookingAtHole(OV3(0, -10, 0))
        let moved = o.step(1.0, Observer.Controls(), a: 0.0, rate: 5.0, accel: 0.4)

        XCTAssertFalse(moved)
        XCTAssertEqual(o.pos, OV3(0, -10, 0))

        // Static observer in Schwarzschild: dt/dτ = (1 - 2M/r)^-1/2.
        XCTAssertLessThan(abs(o.timeDilation - pow(1.0 - 0.2, -0.5)), 1e-12)
    }

    func testCoastingFarAwayIsSpecialRelativity() {
        var o = Observer.lookingAtHole(OV3(0, -2000, 0))
        let beta = 0.6
        let g = 1.0 / (1.0 - beta * beta).squareRoot()

        o.w = OV3(g * beta, 0, 0)
        o.step(1.0, Observer.Controls(), a: 0.5, rate: 10.0, accel: 0.4)

        // 10 M of proper time at γ = 1.25: 12.5 M of coordinate time, 7.5 M travelled.
        XCTAssertLessThan(abs(o.pos[0] - 7.5), 0.02, "\(o.pos[0])")
        XCTAssertLessThan(abs(o.t - 12.5), 0.03, "\(o.t)")
    }

    func testHoveringTakesTheTextbookAcceleration() {
        // Schwarzschild: a = M / (r² sqrt(1 − 2M/r)).
        let o = Observer.lookingAtHole(OV3(0, -10, 0))
        let want = 0.01 / 0.8.squareRoot()

        XCTAssertLessThan(abs(o.feltAcceleration(a: 0.0) - want), 2e-5, "\(o.feltAcceleration(a: 0.0)) vs \(want)")
    }

    func testFreeFallKeepsACircularOrbit() {
        let a = 0.6
        var o = Observer.lookingAtHole(OV3(0, -9, 0))

        o.enterOrbit(a: a)

        let r0 = Kerr.ksR(o.pos, a: a)
        let period = 2.0 * Double.pi / Kerr.keplerOmega(r0, a: a)
        let start = o.pos
        var worst = 0.0

        // Three coordinate-time periods, in steps like the app's frames.
        while o.t < 3.0 * period {
            o.step(1.0 / 60.0, Observer.Controls(), a: a, rate: 6.0, accel: 0.4)
            worst = max(worst, abs(Kerr.ksR(o.pos, a: a) - r0))
        }

        XCTAssertLessThan(worst, 2e-3, "radius drifted by \(worst)")
        XCTAssertLessThan(abs(o.pos[2]), 1e-9)

        // Back near the start after whole periods (to within the last step).
        let d = ((o.pos[0] - start[0]) * (o.pos[0] - start[0]) + (o.pos[1] - start[1]) * (o.pos[1] - start[1])).squareRoot()
        XCTAssertLessThan(d, 0.6, "\(d)")
    }

    func testDroppedFromRestFallsInwards() {
        var o = Observer.lookingAtHole(OV3(0, -12, 0))
        o.free = true

        for _ in 0..<120 {
            o.step(1.0 / 60.0, Observer.Controls(), a: 0.0, rate: 4.0, accel: 0.4)
        }

        let r = Kerr.ksR(o.pos, a: 0.0)

        // Newtonian estimate ½ g t² with t = 8 M: about 0.2 M; relativity changes it a little.
        XCTAssertTrue(r < 11.85 && r > 11.6, "\(r)")
        XCTAssertGreaterThan(o.speed(), 0.03)
    }

    func testChartSwitchPreservesTheMetric() {
        // q = 0 as in the Rust, then with charge (Δ and the time shift change).
        for (a, q) in [(0.0, 0.0), (0.5, 0.0), (0.9, 0.0), (0.998, 0.0), (0.0, 0.6), (0.5, 0.5), (-0.7, 0.4), (0.3, 0.9)] {
            for x in [OV3(3.0, 1.0, 0.7), OV3(-2.2, 0.4, -1.5), OV3(0.3, 2.6, 0.1)] {
                let vs = [OV4(1.3, 0.2, -0.4, 0.6), OV4(0.1, 1.0, 0.3, -0.2), OV4(0.7, -0.5, 0.9, 0.4)]
                var w = vs
                let y = Observer.switchChart(x, &w, a: a, q: q, toPlunge: true)
                let (g0, g1) = (Kerr.metric(x, a: -a, q: q), Kerr.metricS(y, a: a, q: q, sig: -1.0))

                for i in 0..<3 {
                    for j in 0..<3 {
                        let (d0, d1) = (Kerr.dot(g0, vs[i], vs[j]), Kerr.dot(g1, w[i], w[j]))
                        XCTAssertLessThan(abs(d0 - d1), 1e-9, "a=\(a) q=\(q) x=\(x) \(i)\(j): \(d0) vs \(d1)")
                    }
                }

                var back = w
                let z = Observer.switchChart(y, &back, a: a, q: q, toPlunge: false)

                for k in 0..<3 {
                    XCTAssertLessThan(abs(z[k] - x[k]), 1e-10)
                }

                for i in 0..<3 {
                    for k in 0..<4 {
                        XCTAssertLessThan(abs(back[i][k] - vs[i][k]), 1e-9)
                    }
                }
            }
        }
    }

    /// The shader turns the plunging gas's Boyer-Lindquist 4-velocity into chart
    /// components with a sign that depends on the chart. Check both give unit vectors.
    func testPlungingGasVelocityIsUnitInBothCharts() {
        for a in [0.5, 0.9] {
            let ri = Kerr.isco(a: a)

            // Energy and angular momentum of the innermost stable orbit.
            let d = (1.0 - 3.0 / ri + 2.0 * a / pow(ri, 1.5)).squareRoot()
            let (e, l) = ((1.0 - 2.0 / ri + a / pow(ri, 1.5)) / d, ri.squareRoot() * (1.0 - 2.0 * a / pow(ri, 1.5) + a * a / (ri * ri)) / d)

            for r in [0.85 * ri, 0.5 * (ri + Kerr.horizon(a: a)), Kerr.horizon(a: a) + 0.08] {
                let (r2, a2) = (r * r, a * a)
                let delta = r2 - 2.0 * r + a2
                let big = e * (r2 + a2) - a * l
                let ur = -max(big * big - delta * (r2 + (l - a * e) * (l - a * e)), 0.0).squareRoot() / r2
                let ut = ((r2 + a2 + 2.0 * a2 / r) * e - 2.0 * a * l / r) / delta
                let uphi = ((1.0 - 2.0 / r) * l + 2.0 * a * e / r) / delta

                for (sig, c) in [(1.0, -a), (-1.0, a)] {
                    // As in trace.frag: (T, r, φ) components, sign-flipped.
                    let (ct, cr, cphi) = (ut - sig * 2.0 * r / delta * ur, -ur, -(uphi - sig * a / delta * ur))

                    // A point on the equator, and ∂x/∂r, ∂x/∂φ there: x + iy = (r + ic) e^{iφ}.
                    let (x, y) = (r, c)
                    let (xr, yr) = ((r * x + c * y) / (r2 + a2), (r * y - c * x) / (r2 + a2))
                    let u = OV4(-ct, -(cr * xr - cphi * y), -(cr * yr + cphi * x), 0.0)
                    let g = Kerr.metricS(OV3(x, y, 0.0), a: c, sig: sig)
                    let n = Kerr.dot(g, u, u)

                    XCTAssertLessThan(abs(n + 1.0), 1e-8, "a=\(a) r=\(r) sig=\(sig): u·u = \(n)")
                }
            }
        }
    }

    /// The same with charge: Kerr–Newman E, L from Kerr.circularEL, u^r from Kerr.plungeUr,
    /// Δ = r² − 2r + a² + q², and the chart shift dt = (2r − q²)/Δ dr.
    func testPlungingGasVelocityIsUnitInBothChartsWithCharge() {
        for (a, q) in [(0.5, 0.4), (0.9, 0.3), (0.0, 0.7), (-0.5, 0.5)] {
            let ri = Kerr.isco(a: a, q: q)
            let (e, l) = Kerr.circularEL(ri, a: a, q: q)

            for r in [0.85 * ri, 0.5 * (ri + Kerr.horizon(a: a, q: q)), Kerr.horizon(a: a, q: q) + 0.08] {
                let (r2, a2, q2) = (r * r, a * a, q * q)
                let delta = r2 - 2.0 * r + a2 + q2
                let ur = Kerr.plungeUr(r, a: a, q: q)
                let p = (r2 + a2) * e - a * l
                let ut = ((r2 + a2) / delta * p + a * (l - a * e)) / r2
                let uphi = (a / delta * p + (l - a * e)) / r2

                for (sig, c) in [(1.0, -a), (-1.0, a)] {
                    let (ct, cr, cphi) = (ut - sig * (2.0 * r - q2) / delta * ur, -ur, -(uphi - sig * a / delta * ur))
                    let (x, y) = (r, c)
                    let (xr, yr) = ((r * x + c * y) / (r2 + a2), (r * y - c * x) / (r2 + a2))
                    let u = OV4(-ct, -(cr * xr - cphi * y), -(cr * yr + cphi * x), 0.0)
                    let g = Kerr.metricS(OV3(x, y, 0.0), a: c, q: q, sig: sig)
                    let n = Kerr.dot(g, u, u)

                    XCTAssertLessThan(abs(n + 1.0), 1e-8, "a=\(a) q=\(q) r=\(r) sig=\(sig): u·u = \(n)")
                }
            }
        }
    }

    /// Anyone at a point feels the same tidal field's trace (zero in vacuum), and a
    /// hovering observer in Schwarzschild feels −2M/r³ along the radius, M/r³ across.
    func testTidalReadoutHoveringAndFalling() {
        let r = 10.0
        let hover = Observer.lookingAtHole(OV3(r, 0, 0))
        var ev = hover.tidal(a: 0.0)
        let m3 = pow(r, -3)

        XCTAssertTrue(abs(ev[0] / (-2.0 * m3) - 1.0) < 1e-3 && abs(ev[2] / m3 - 1.0) < 1e-3, "\(ev)")

        // Falling in, inside the horizon: still traceless, and the radial stretch of
        // a radial infaller in Schwarzschild is still −2M/r³ (boosts along r leave it).
        var o = Observer.lookingAtHole(OV3(0, -8, 0))
        o.free = true

        while Kerr.ksR(o.pos, a: 0.0) > 1.0 {
            o.step(1e-3, Observer.Controls(), a: 0.0, rate: 0.3, accel: 0.4)
        }

        XCTAssertNotNil(o.plunge)
        let rr = Kerr.ksR(o.pos, a: 0.0)

        ev = o.tidal(a: 0.0)
        XCTAssertLessThan(abs(ev.sum()), 1e-3 * abs(ev[0]), "\(ev)")
        XCTAssertLessThan(abs(ev[0] / (-2.0 * pow(rr, -3)) - 1.0), 2e-3, "r \(rr): \(ev)")
    }

    func testRadialPlungeTakesTheTextbookProperTime() {
        // Schwarzschild, dropped from rest at r0: τ(r) = √(r0³/8) [2√(x(1−x)) + acos(2x−1)], x = r/r0.
        let r0 = 8.0
        var o = Observer.lookingAtHole(OV3(0, -r0, 0))

        o.free = true

        var (tau, crossed) = (0.0, false)
        let target = 0.5

        while Kerr.ksR(o.pos, a: 0.0) > target && tau < 200.0 {
            let before = o.tau

            o.step(1e-3, Observer.Controls(), a: 0.0, rate: 0.3, accel: 0.4)
            tau += o.tau - before
            crossed = crossed || Kerr.ksR(o.pos, a: 0.0) < 2.0
        }

        XCTAssertTrue(crossed, "never crossed the horizon")

        let x = Kerr.ksR(o.pos, a: 0.0) / r0
        let exact = (r0 * r0 * r0 / 8.0).squareRoot() * (2.0 * (x * (1.0 - x)).squareRoot() + acos(2.0 * x - 1.0))

        XCTAssertLessThan(abs(tau - exact), 2e-3 * exact, "τ = \(tau), textbook \(exact)")
    }

    func testFallingInCrossesTheHorizonAndEndsInside() {
        // q = 0 as in the Rust, then charged holes (the fall ends at the inner horizon).
        for (a, q) in [(0.0, 0.0), (0.9, 0.0), (0.0, 0.6), (0.5, 0.5)] {
            var o = Observer.lookingAtHole(OV3(0, -6, 1))
            o.free = true

            for _ in 0..<4000 {
                o.step(1.0 / 60.0, Observer.Controls(), a: a, q: q, rate: 4.0, accel: 0.4)
            }

            let r = Kerr.ksR(o.pos, a: a)

            XCTAssertTrue([o.pos.x, o.pos.y, o.pos.z, o.w.x, o.w.y, o.w.z].allSatisfy { $0.isFinite }, "a=\(a) q=\(q)")
            XCTAssertLessThan(r, Kerr.horizon(a: a, q: q), "a=\(a) q=\(q): stopped at r=\(r)")
            XCTAssertTrue(o.plunge?.ended ?? false, "a=\(a) q=\(q): the fall did not end")
        }
    }

    func testCameraLooksAtTheHole() {
        let o = Observer.lookingAtHole(OV3(3, -4, 12))
        let m = Observer.qmat(o.orientation)
        let f = OV3(-m[0][2], -m[1][2], -m[2][2])
        let want = obsUnit(OV3(-3, 4, -12))

        for i in 0..<3 {
            XCTAssertLessThan(abs(f[i] - want[i]), 1e-12)
        }
    }

    func testFrameDraggingCarriesTheObserverInsideTheErgosphere() {
        let a = 0.998
        var o = Observer.lookingAtHole(OV3(1.5, 0, 0))
        let moved = o.step(0.1, Observer.Controls(), a: a, rate: 1.0, accel: 0.4)

        XCTAssertTrue(moved && o.drag > 0.0)

        // Co-rotation is in +φ for a > 0.
        XCTAssertGreaterThan(o.pos[1], 0.0, "\(o.pos)")
    }

    func testObserverPlacedInsideTheHorizonIsPushedOut() {
        // |x| = 1.6 but Kerr-Schild r ≈ 1.42 < r₊ = 1.436 for a = 0.9.
        var o = Observer.lookingAtHole(OV3(0, -1.386, 0.8))

        o.step(1.0 / 60.0, Observer.Controls(), a: 0.9, rate: 4.0, accel: 0.4)
        XCTAssertTrue(o.pos.x.isFinite && o.pos.y.isFinite && o.pos.z.isFinite)
        XCTAssertGreaterThan(Kerr.ksR(o.pos, a: 0.9), Kerr.horizon(a: 0.9) + 0.03)

        // Raising the horizon under a parked observer (spin 0.998 -> 0) must also be safe.
        o = Observer.lookingAtHole(OV3(0, -1.3, 0.3))
        o.step(1.0 / 60.0, Observer.Controls(), a: 0.0, rate: 4.0, accel: 0.4)
        XCTAssertTrue(Kerr.ksR(o.pos, a: 0.0) > 2.03 && o.timeDilation.isFinite)
    }

    func testForcedCorotationKeepsItsRadius() {
        let a = 0.9
        var o = Observer.lookingAtHole(Kerr.position(r: 1.6, theta: 1.0, a: a))
        let r0 = Kerr.ksR(o.pos, a: a)

        for _ in 0..<1200 {
            o.step(1.0 / 60.0, Observer.Controls(), a: a, rate: 4.0, accel: 0.4)
        }

        XCTAssertLessThan(abs(Kerr.ksR(o.pos, a: a) - r0), 1e-3, "\(r0) -> \(Kerr.ksR(o.pos, a: a))")
    }

    func testObserverCannotCrossTheHorizon() {
        var o = Observer.lookingAtHole(OV3(0, -3, 0.2))
        let thrust = Observer.Controls(thrust: OV3(0, 0, 1))

        for _ in 0..<600 {
            o.step(1.0 / 60.0, thrust, a: 0.7, rate: 5.0, accel: 0.4)
            XCTAssertGreaterThan(Kerr.ksR(o.pos, a: 0.7), Kerr.horizon(a: 0.7) + 0.03)
        }
    }

    // MARK: - Charge (closed forms)

    /// Static observer in Reissner–Nordström: dt/dτ = 1/√(1 − 2/r + q²/r²).
    func testReissnerNordstromStaticTimeDilation() {
        for (r, q) in [(10.0, 0.5), (4.0, 0.9), (3.0, 1.0)] {
            var o = Observer.lookingAtHole(OV3(0, -r, 0))
            let moved = o.step(1.0, Observer.Controls(), a: 0.0, q: q, rate: 5.0, accel: 0.4)

            XCTAssertFalse(moved)
            let want = 1.0 / (1.0 - 2.0 / r + q * q / (r * r)).squareRoot()
            XCTAssertLessThan(abs(o.timeDilation - want), 1e-12, "r \(r) q \(q)")
            let (u, _) = obsStaticState(OV3(0, -r, 0), a: 0, q: q)
            XCTAssertLessThan(abs(Observer.timeDilation(u: u) - want), 1e-12)
        }
    }

    /// Static RN observer feels (1/r² − q²/r³)/√(1 − 2/r + q²/r²), both from the rocket's
    /// held course and from the ingoing-chart readout.
    func testReissnerNordstromHoveringAcceleration() {
        for (r, q) in [(10.0, 0.5), (5.0, 0.9), (4.0, 1.0)] {
            let f = 1.0 - 2.0 / r + q * q / (r * r)
            let want = (1.0 / (r * r) - q * q / (r * r * r)) / f.squareRoot()
            let o = Observer.lookingAtHole(OV3(0, -r, 0))

            XCTAssertLessThan(abs(o.feltAcceleration(a: 0.0, q: q) - want), 2e-5, "r \(r) q \(q): \(o.feltAcceleration(a: 0.0, q: q)) vs \(want)")

            let x = OV3(0.6 * r, -0.8 * r, 0)
            let (u, e) = obsStaticState(x, a: 0, q: q)
            let felt = Observer.feltAcceleration(x: x, u: u, dudtau: .zero, a: 0, q: q)

            XCTAssertLessThan(abs(felt / want - 1.0), 1e-6, "r \(r) q \(q): \(felt) vs \(want)")

            // The same size in the tetrad, pointing away from the hole (outward thrust).
            let v = Observer.feltAccelerationVector(x: x, u: u, dudtau: .zero, tetrad: e, a: 0, q: q)
            let len = (v * v).sum().squareRoot()

            XCTAssertLessThan(abs(len / want - 1.0), 1e-6)
            XCTAssertGreaterThan((v * OV3(0.6, -0.8, 0)).sum(), 0.98 * len)
        }
    }

    /// Static RN observer: radial tidal eigenvalue −2/r³ + 3q²/r⁴, transverse 1/r³ − q²/r⁴,
    /// trace q²/r⁴ (the field's energy density).
    func testReissnerNordstromTides() {
        for (r, q) in [(10.0, 0.8), (6.0, 1.0), (4.0, 0.6)] {
            let radial = -2.0 / pow(r, 3) + 3.0 * q * q / pow(r, 4)
            let across = 1.0 / pow(r, 3) - q * q / pow(r, 4)
            let o = Observer.lookingAtHole(OV3(r, 0, 0))
            let ev = o.tidal(a: 0.0, q: q)

            XCTAssertTrue(abs(ev[0] / radial - 1.0) < 1e-3 && abs(ev[1] / across - 1.0) < 1e-3 && abs(ev[2] / across - 1.0) < 1e-3, "r \(r) q \(q): \(ev)")
            XCTAssertLessThan(abs(ev.sum() - q * q / pow(r, 4)), 1e-3 * abs(radial))

            let x = OV3(0, r, 0)
            let (u, e) = obsStaticState(x, a: 0, q: q)
            let ev2 = Observer.tidalEigenvalues(x: x, u: u, tetrad: e, a: 0, q: q)

            XCTAssertTrue(abs(ev2[0] / radial - 1.0) < 1e-3 && abs(ev2[2] / across - 1.0) < 1e-3, "r \(r) q \(q): \(ev2)")
        }
    }

    /// A circular Kerr–Newman orbit stays circular in free fall.
    func testFreeFallKeepsAChargedCircularOrbit() {
        let (a, q) = (0.5, 0.6)
        var o = Observer.lookingAtHole(OV3(0, -8, 0))

        o.enterOrbit(a: a, q: q)

        let r0 = Kerr.ksR(o.pos, a: a)
        let period = 2.0 * Double.pi / Kerr.keplerOmega(r0, a: a, q: q)
        var worst = 0.0

        while o.t < 2.0 * period {
            o.step(1.0 / 60.0, Observer.Controls(), a: a, q: q, rate: 6.0, accel: 0.4)
            worst = max(worst, abs(Kerr.ksR(o.pos, a: a) - r0))
        }

        XCTAssertLessThan(worst, 2e-3, "radius drifted by \(worst)")
        XCTAssertEqual(o.feltAcceleration(a: a, q: q), 0.0)
    }

    /// The hovering rocket's readout and the ingoing-chart readout agree off the axis in
    /// Kerr–Newman (where the reference observer is static).
    func testIngoingReadoutsMatchTheRocket() {
        let (a, q) = (0.7, 0.5)
        let x = OV3(0, -9, 3)
        let o = Observer.lookingAtHole(x)

        // The rocket's reference observer in the physical ingoing chart: spin a, t = −T,
        // and the outgoing/ingoing charts agree on ∂_t for a static observer.
        let (u, e) = obsStaticState(x, a: a, q: q)
        let felt = Observer.feltAcceleration(x: x, u: u, dudtau: .zero, a: a, q: q)

        XCTAssertLessThan(abs(felt / o.feltAcceleration(a: a, q: q) - 1.0), 1e-3)
        let (t1, t2) = (o.tidal(a: a, q: q), Observer.tidalEigenvalues(x: x, u: u, tetrad: e, a: a, q: q))

        for i in 0..<3 {
            XCTAssertLessThan(abs(t1[i] - t2[i]), 1e-3 * abs(t1[0]), "\(t1) vs \(t2)")
        }
    }

    /// Gyroscopes held by a static observer: no precession in Schwarzschild or
    /// Reissner–Nordström; Lense–Thirring 2J/r³ about +z far out on the spin axis.
    func testGyroscopePrecession() {
        for q in [0.0, 0.7] {
            let x = OV3(3, -6, 2)
            let (u, e) = obsStaticState(x, a: 0, q: q)
            let w = Observer.gyroscopePrecession(x: x, u: u, tetrad: e, dtetrad: [.zero, .zero, .zero], a: 0, q: q)

            XCTAssertLessThan((w * w).sum().squareRoot(), 1e-9, "q \(q): \(w)")
        }

        for (a, q) in [(0.9, 0.0), (-0.6, 0.0), (0.6, 0.5)] {
            let r = 100.0
            let x = OV3(0, 0, r)
            let (u, e) = obsStaticState(x, a: a, q: q)
            let w = Observer.gyroscopePrecession(x: x, u: u, tetrad: e, dtetrad: [.zero, .zero, .zero], a: a, q: q)
            let want = 2.0 * a / (r * r * r)

            XCTAssertLessThan(abs(w.z / want - 1.0), 0.03, "a \(a) q \(q): \(w) vs \(want)")
            XCTAssertLessThan(abs(w.x) + abs(w.y), 1e-3 * abs(want))
        }
    }
}
