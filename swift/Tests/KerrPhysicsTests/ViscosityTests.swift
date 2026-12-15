// Ported from the tests in src/viscosity.rs.
import XCTest
@testable import KerrPhysics

final class ViscosityTests: XCTestCase {
    /// Keplerian shear, Ω ∝ r^{-3/2}: the flux is (3/2) ν Σ r Ω, outwards.
    func testKeplerianShearCarriesAngularMomentumOut() {
        let (r, alpha, cs) = (10.0, 0.1, 0.03)
        let om = { (r: Double) in pow(r, -1.5) }
        let h = 1e-4
        let f = Viscosity.faceFlux(alpha: alpha, cs: cs, omF: om(r), sigL: 1.0, sigR: 1.0,
                                   omL: om(r - h), omR: om(r + h), rL: r - h, rR: r + h, rf: r)
        let want = 1.5 * alpha * cs * cs / om(r) * r * om(r)

        XCTAssertLessThan(abs(f / want - 1.0), 1e-6, "\(f) vs \(want)")
    }

    /// A ring of gas on Keplerian orbits spreads: mass moves in and angular
    /// momentum out, mass conserved to round-off and angular momentum to the
    /// torque's discretisation (Lynden-Bell & Pringle
    /// 1974). Axisymmetric 1D update with the same face flux and the same
    /// logarithmic grid as hydro.frag; Σ follows from the angular momentum.
    func testSpreadingRingConservesAndSpreads() {
        let n = 200
        let (rmin, dl) = (2.0, log(100.0 / 2.0) / 200.0)
        let rc = { (i: Int) in rmin * exp((Double(i) + 0.5) * dl) }
        let rf = { (i: Int) in rmin * exp(Double(i) * dl) } // face below cell i
        let om = { (r: Double) in pow(r, -1.5) }
        let j = { (r: Double) in r * r * om(r) } // specific angular momentum

        // Area of cell i (per radian): r² dl.
        let area = { (i: Int) in rc(i) * rc(i) * dl }
        let ring = { (i: Int) -> Double in
            let z = (rc(i) - 15.0) / 1.5
            return exp(-(z * z))
        }

        var sig: [Double] = (0..<n).map(ring)
        let total = { (s: [Double]) in (0..<n).map { s[$0] * area($0) }.reduce(0, +) }
        let ang = { (s: [Double]) in (0..<n).map { s[$0] * j(rc($0)) * area($0) }.reduce(0, +) }
        let meanR = { (s: [Double]) in (0..<n).map { s[$0] * rc($0) * area($0) }.reduce(0, +) / total(s) }
        let (m0, l0, r0) = (total(sig), ang(sig), meanR(sig))
        let (alpha, cs) = (0.1, 0.05)
        let dt = 0.2 * dl * dl / (alpha * cs * cs)

        for _ in 0..<4000 {
            // Angular momentum through each interior face (closed outer and inner edges).
            var tq = [Double](repeating: 0.0, count: n + 1)

            for i in 1..<n {
                let r = rf(i)
                tq[i] = r * Viscosity.faceFlux(alpha: alpha, cs: cs, omF: om(r), sigL: sig[i - 1], sigR: sig[i],
                                               omL: om(rc(i - 1)), omR: om(rc(i)), rL: rc(i - 1), rR: rc(i), rf: r)
            }

            // The torque divergence changes each ring's angular momentum; on fixed
            // Keplerian orbits that is a change of mass dΣ = dL / j. To conserve
            // both, the mass moves between rings: the flux of mass through a face is
            // the torque gradient over dj/dr (Pringle 1981, eq. 2.10).
            var mflux = [Double](repeating: 0.0, count: n + 1)

            for i in 1..<n {
                let r = rf(i)
                let djdr = 0.5 * pow(r, -0.5)
                let dtq = (i + 1 <= n && i >= 1) ? (tq[min(i + 1, n)] - tq[i - 1]) / (rf(min(i + 1, n)) - rf(i - 1)) : 0.0

                mflux[i] = -dtq / djdr
            }

            for i in 0..<n {
                sig[i] -= dt * (mflux[i + 1] - mflux[i]) / area(i)
            }
        }

        let (m1, l1) = (total(sig), ang(sig))

        XCTAssertLessThan(abs(m1 / m0 - 1.0), 1e-9, "mass \(m0) → \(m1)")

        // Angular momentum is conserved up to the discretisation of the torque.
        XCTAssertLessThan(abs(l1 / l0 - 1.0), 2e-3, "angular momentum \(l0) → \(l1)")

        // Most of the mass moves in while a little carries the angular momentum out
        // (the mass-weighted mean radius rises, as conserving Σ m √r requires).
        let inside = { (s: [Double]) in (0..<n).filter { rc($0) < 15.0 }.map { s[$0] * area($0) }.reduce(0, +) }
        let start: [Double] = (0..<n).map(ring)

        XCTAssertGreaterThan(inside(sig), inside(start) * 1.05, "\(inside(sig)) vs \(inside(start))")
        XCTAssertGreaterThan(meanR(sig), r0)

        let outer = (0..<n).filter { rc($0) > 20.0 }.map { sig[$0] * area($0) }.reduce(0, +)
        XCTAssertGreaterThan(outer, 1e-3 * m0, "no outward spreading")
    }
}
