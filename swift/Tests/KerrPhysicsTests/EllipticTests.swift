// Ported from the tests in ../src/elliptic.rs, plus Kerr–Newman checks.
import XCTest
import KerrPhysics

final class EllipticTests: XCTestCase {
    typealias E = Elliptic

    /// Carlson 1995's published check values, and the classical identities
    /// K(k) = R_F(0, 1 − k², 1) and R_C(x, y) = R_F(x, y, y).
    func testCarlsonCheckValues() {
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-13 * abs(b) }
        XCTAssert(close(E.rf(1.0, 2.0, 0.0), 1.311_028_777_146_1), "\(E.rf(1.0, 2.0, 0.0))")
        XCTAssert(close(E.rf(2.0, 3.0, 4.0), 0.584_082_841_677_15), "\(E.rf(2.0, 3.0, 4.0))")
        XCTAssert(close(E.rc(0.0, 0.25), Double.pi), "\(E.rc(0.0, 0.25))")
        XCTAssert(close(E.rc(2.25, 2.0), log(2.0)), "\(E.rc(2.25, 2.0))")
        XCTAssert(close(E.rj(0.0, 1.0, 2.0, 3.0), 0.776_886_237_785_82), "\(E.rj(0.0, 1.0, 2.0, 3.0))")
        XCTAssert(close(E.rj(2.0, 3.0, 4.0, 5.0), 0.142_975_796_671_57), "\(E.rj(2.0, 3.0, 4.0, 5.0))")

        // K(1/√2) = Γ(1/4)² / (4√π).
        let k = pow(3.625_609_908_221_908, 2) / (4.0 * Double.pi.squareRoot())

        XCTAssert(close(E.rf(0.0, 0.5, 1.0), k), "\(E.rf(0.0, 0.5, 1.0)) vs \(k)")
        XCTAssert(close(E.rc(3.0, 5.0), E.rf(3.0, 5.0, 5.0)))

        // R_J(x, y, z, z) = R_D(x, y, z): R_D(0, 2, 1) = 1.797 210 352 103 4 (Carlson 1995).
        XCTAssert(close(E.rj(0.0, 2.0, 1.0, 1.0), 1.797_210_352_103_4), "\(E.rj(0.0, 2.0, 1.0, 1.0))")
    }

    /// The closed-form quartic integral against brute quadrature.
    func testQuarticIntegralMatchesQuadrature() {
        let roots = [7.0, 3.0, 1.0, -2.0]
        let (y, x) = (7.0, 40.0)
        let (n, w) = E.gaussLegendre(40)
        let umax = (x - y).squareRoot()
        var q = 0.0

        for (t, wi) in zip(n, w) {
            let u = 0.5 * umax * (t + 1.0)
            let r = y + u * u

            q += 0.5 * umax * wi * 2.0 / ((r - 3.0) * (r - 1.0) * (r + 2.0)).squareRoot()
        }

        let c = E.quarticIntegral(roots, y: y, x: x)
        XCTAssert(abs(c / q - 1.0) < 1e-12, "\(c) vs \(q)")
    }

    /// Schwarzschild limit: Δφ − π → 4/b at large b (weak-field deflection).
    func testSchwarzschildWeakDeflection() {
        let b = 2000.0
        let phi = E.equatorialBounce(a: 0.0, lam: b, r0: 1e9)!.phi
        let defl = phi - Double.pi

        // 4M/b + (15π/4 − 4)(M/b)² … ; the far end at 10⁹ costs 2b/r₀.
        let want = 4.0 / b + (15.0 * Double.pi / 4.0) / (b * b) - 2.0 * b / 1e9

        XCTAssert(abs(defl / want - 1.0) < 2e-3, "\(defl) vs \(want)")
    }

    // MARK: Kerr–Newman

    /// The Ferrari roots are roots of R(r) = (r² + a² − aλ)² − Δ(λ − a)², all real for a
    /// scattered photon, with the turning point outside the photon orbit; none for capture.
    func testKerrNewmanEquatorialRootsAreRoots() {
        for (a, q) in [(0.0, 0.5), (0.7, 0.5), (-0.6, 0.3), (0.3, 0.9)] {
            for lam in [-12.0, -8.0, 7.0, 10.0, 50.0] {
                guard let roots = E.equatorialRoots(a: a, q: q, lam: lam) else {
                    XCTFail("a \(a) q \(q) λ \(lam): no roots")
                    continue
                }

                for r in roots {
                    let delta = r * r - 2.0 * r + a * a + q * q
                    let big = r * r + a * a - a * lam
                    let rr = big * big - delta * (lam - a) * (lam - a)
                    let scale = pow(max(abs(r), 1.0), 4) + lam * lam * max(abs(r), 1.0) * max(abs(r), 1.0)

                    XCTAssert(abs(rr) < 1e-11 * scale, "a \(a) q \(q) λ \(lam) r \(r): R = \(rr)")
                }

                XCTAssert(roots[3] > Kerr.horizon(a: a, q: q), "turning point \(roots[3])")
            }

            // λ = 0 hits the hole.
            XCTAssertNil(E.equatorialRoots(a: a, q: q, lam: 0.5))
        }
    }

    /// Charge → 0: the Ferrari path agrees with the Kerr cubic.
    func testChargeContinuity() {
        for (a, lam) in [(0.0, 9.0), (0.6, 8.0), (0.6, -9.0), (-0.9, 12.0)] {
            let k = E.equatorialBounce(a: a, lam: lam, r0: 1e4)!
            let n = E.equatorialBounce(a: a, q: 1e-7, lam: lam, r0: 1e4)!

            XCTAssertEqual(k.rt, n.rt, accuracy: 1e-9)
            XCTAssertEqual(k.mino, n.mino, accuracy: 1e-9 * abs(k.mino))
            XCTAssertEqual(k.phi, n.phi, accuracy: 1e-9)
        }
    }

    /// Reissner–Nordström weak deflection: charge reduces the bending by 3πQ²/(4b²) at
    /// second order (−16 M Q²/b³ at third; Eiroa, Romero & Torres 2002).
    func testReissnerNordstromWeakDeflectionCorrection() {
        let (b, q, r0) = (300.0, 0.8, 1e9)
        let d0 = E.equatorialBounce(a: 0.0, lam: b, r0: r0)!.phi
        let dq = E.equatorialBounce(a: 0.0, q: q, lam: b, r0: r0)!.phi
        let want = -3.0 * Double.pi * q * q / (4.0 * b * b)

        XCTAssert(abs((dq - d0) / want - 1.0) < 5e-2, "\(dq - d0) vs \(want)")
    }

    /// The Mino time from R_F against direct quadrature of ∫ dr / √R with the KN potential.
    func testKerrNewmanMinoTimeMatchesQuadrature() {
        let (a, q, lam, r0) = (0.7, 0.5, 9.0, 60.0)
        let bounce = E.equatorialBounce(a: a, q: q, lam: lam, r0: r0)!
        let (n, w) = E.gaussLegendre(64)
        let umax = (r0 - bounce.rt).squareRoot()
        var s = 0.0

        // r = rt + u²: R ≈ R'(rt) u² near u = 0, so 2u/√R is smooth.
        for (t, wi) in zip(n, w) {
            let u = 0.5 * umax * (t + 1.0)
            let r = bounce.rt + u * u
            let delta = r * r - 2.0 * r + a * a + q * q
            let big = r * r + a * a - a * lam
            let rr = big * big - delta * (lam - a) * (lam - a)

            s += 0.5 * umax * wi * 2.0 * u / rr.squareRoot()
        }

        XCTAssert(abs(bounce.mino / (2.0 * s) - 1.0) < 1e-6, "\(bounce.mino) vs \(2.0 * s)")
    }
}
