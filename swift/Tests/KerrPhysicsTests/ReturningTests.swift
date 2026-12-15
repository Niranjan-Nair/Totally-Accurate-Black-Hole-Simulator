import XCTest
import KerrPhysics

/// Ported from the tests in src/returning.rs, with a Kerr–Newman check added.
final class ReturningTests: XCTestCase {
    static func checkBudget(_ name: String, _ r: Returning) {
        print("\(name): first return \(String(format: "%.4f", r.fraction)), all orders \(String(format: "%.4f", r.totalFraction)) in \(r.orders) terms, peak T ×\(String(format: "%.4f", r.peakBoost)), fates \(r.fates)")
        let sum = r.fates.reduce(0.0, +)

        XCTAssert(abs(sum - 1.0) < 1e-9, "\(name): \(sum)")
        XCTAssert(r.fates[3] < 0.01, "\(name): unresolved \(r.fates[3])")
        XCTAssert(r.orders < 50 && r.totalFraction >= r.fraction, name)
        XCTAssert(r.flux.allSatisfy { $0.isFinite && $0 >= 0.0 }, name)
    }

    /// About 1% of the light returns without spin and about a fifth at a = 0.998
    /// (Agol & Krolik 2000; Wilkins et al. 2020). Every photon is accounted for,
    /// and the series over repeated returns converges, adding a few percent.
    func testReturningLightBudgetAndSeries() {
        let slow = Returning.compute(a: 0.0, rOut: 30.0, torque: 0.0)
        let fast = Returning.compute(a: 0.998, rOut: 30.0, torque: 0.0)

        for (name, r) in [("a=0", slow), ("a=0.998", fast)] {
            Self.checkBudget(name, r)
        }

        XCTAssert(slow.fraction > 0.005 && slow.fraction < 0.03, "\(slow.fraction)")
        XCTAssert(fast.fraction > 0.15 && fast.fraction < 0.3, "\(fast.fraction)")

        // Repeat returns add a few percent of the disk's light, no more.
        XCTAssert(fast.totalFraction - fast.fraction < 0.1 && fast.totalFraction - fast.fraction > 0.003)
        XCTAssert(fast.peakBoost > 1.0 && fast.peakBoost < 1.2)

        // Without spin hardly any light lands on the disk, so the landed share of
        // photons is small; most escape.
        XCTAssert(slow.fates[2] > 0.8 && slow.fates[0] < 0.05, "\(slow.fates)")
    }

    /// Counter-rotating disks start far out (9 M), so almost nothing returns.
    func testRetrogradeDiskReturnsLittle() {
        let r = Returning.compute(a: -0.9, rOut: 40.0, torque: 0.0)
        XCTAssert(r.fraction < 0.02, "\(r.fraction)")
    }

    /// Kerr–Newman: the budget still closes, the returned share is a proper fraction,
    /// and it goes over continuously to Kerr as q → 0. Charge pulls the ISCO in (as spin
    /// does), so more light returns than without it.
    func testKerrNewmanReturns() {
        let kn = Returning.compute(a: 0.7, q: 0.5, rOut: 30.0, torque: 0.0)
        let small = Returning.compute(a: 0.7, q: 1e-3, rOut: 30.0, torque: 0.0)
        let kerr = Returning.compute(a: 0.7, rOut: 30.0, torque: 0.0)

        Self.checkBudget("a=0.7 q=0.5", kn)
        Self.checkBudget("a=0.7 q=1e-3", small)
        XCTAssert(kn.fraction > 0.0 && kn.fraction < 1.0, "\(kn.fraction)")
        XCTAssert(kn.totalFraction < 1.0, "\(kn.totalFraction)")
        XCTAssert(kn.fraction > kerr.fraction, "\(kn.fraction) vs Kerr \(kerr.fraction)")
        XCTAssert(abs(small.fraction - kerr.fraction) < 0.02 * kerr.fraction, "\(small.fraction) vs \(kerr.fraction)")
        XCTAssert(abs(small.peakBoost - kerr.peakBoost) < 1e-3, "\(small.peakBoost) vs \(kerr.peakBoost)")

        for r in [5.0, 10.0, 20.0] {
            XCTAssert(abs(small.at(r) - kerr.at(r)) <= 0.05 * kerr.at(r) + 1e-12, "at \(r): \(small.at(r)) vs \(kerr.at(r))")
        }
    }

    /// Interpolation: zero below the inner ring's half-spacing ramp, the last ring's value outside.
    func testAtInterpolates() {
        let r = Returning.compute(a: 0.5, rOut: 20.0, torque: 0.0)
        XCTAssertEqual(r.at(r.r[3]), r.flux[3], accuracy: 1e-15)
        let mid = 0.5 * (r.r[3] + r.r[4])

        XCTAssertEqual(r.at(mid), 0.5 * (r.flux[3] + r.flux[4]), accuracy: 1e-12 * r.flux[3])
        XCTAssertEqual(r.at(r.r[0] - (r.r[1] - r.r[0]) * 1.01), 0.0)
        XCTAssertEqual(r.at(100.0), r.flux.last!)
    }
}
