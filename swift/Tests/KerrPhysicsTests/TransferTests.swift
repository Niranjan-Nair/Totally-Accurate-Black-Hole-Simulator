// Ported from the tests in src/transfer.rs.
import XCTest
@testable import KerrPhysics

final class TransferTests: XCTestCase {
    /// Integrate a slab of thickness `l` sampled at n + 1 points, the old way
    /// (source and absorption at the near end of each step) and the new way.
    func slab(_ n: Int, _ l: Double, _ alpha: (Double) -> Double, _ src: (Double) -> Double) -> (Double, Double) {
        let h = l / Double(n)
        var (oldG, oldC) = (0.0, 1.0)
        var (g, c) = (0.0, 1.0)

        for i in 0..<n {
            let (s0, s1) = (Double(i) * h, Double(i + 1) * h)
            let absorb = 1.0 - exp(-alpha(s0) * h)

            oldG += oldC * absorb * src(s0)
            oldC *= 1.0 - absorb
            Transfer.segment(glow: &g, clear: &c, a0: alpha(s0), s0: src(s0), a1: alpha(s1), s1: src(s1), len: h)
        }

        return (oldG, g)
    }

    /// A uniform slab: I = S (1 − e^{−τ}) exactly, for any step.
    func testUniformSlabIsExact() {
        for (alpha, n) in [(0.1, 3), (2.0, 5), (40.0, 2)] {
            let g = slab(n, 1.0, { _ in alpha }, { _ in 0.7 }).1
            let want = 0.7 * (1.0 - exp(-alpha))

            XCTAssertLessThan(abs(g - want), 1e-12, "α \(alpha): \(g) vs \(want)")
        }
    }

    /// A source rising linearly into a slab of constant absorption (a stellar
    /// atmosphere seen from outside): I = ∫ S(t) e^{−t} dt in closed form. The new
    /// scheme is exact; the old one is first order and biased towards the near side.
    func testLinearSourceSlab() {
        let (alpha, tau) = (3.0, 3.0)
        let s = { (x: Double) in 1.0 + 2.0 * alpha * x } // S = 1 + 2τ

        // ∫₀^T (1 + 2t) e^{−t} dt = 3 − (3 + 2T) e^{−T}
        let want = 3.0 - (3.0 + 2.0 * tau) * exp(-tau)
        let (old, new) = slab(6, tau / alpha, { _ in alpha }, s)

        XCTAssertLessThan(abs(new / want - 1.0), 1e-12, "\(new) vs \(want)")
        XCTAssertGreaterThan(abs(old / want - 1.0), 0.1, "old scheme \(old) vs \(want)")
    }

    /// Absorption varying along the path (density falling off, here not purely
    /// exponentially): second order, the error dropping 4× per halving of the step.
    func testVaryingAbsorptionConvergesAtSecondOrder() {
        let alpha = { (x: Double) in 4.0 * exp(-2.0 * x * x - x) }
        let src = { (x: Double) in 1.0 + x }
        let reference = slab(200_000, 1.5, alpha, src).1
        let e1 = abs(slab(20, 1.5, alpha, src).1 - reference)
        let e2 = abs(slab(40, 1.5, alpha, src).1 - reference)
        let rate = log2(e1 / e2)

        XCTAssertGreaterThan(rate, 1.8, "order \(rate) (\(e1) → \(e2))")
        let old = abs(slab(20, 1.5, alpha, src).0 - reference)
        XCTAssertLessThan(e1, 0.2 * old, "new \(e1) vs old \(old)")
    }

    /// Stepping from empty space straight into opaque gas sees the gas's source,
    /// not the empty side's.
    func testEnteringOpaqueGasSeesItsSurface() {
        // The step from vacuum adds nothing (the surface lies at the first sample
        // inside); the next, through the gas, sees its source.
        var (g, c) = (0.0, 1.0)

        Transfer.segment(glow: &g, clear: &c, a0: 0.0, s0: 0.0, a1: 1e3, s1: 0.8, len: 0.5)
        XCTAssertEqual(g, 0.0)
        XCTAssertEqual(c, 1.0)
        Transfer.segment(glow: &g, clear: &c, a0: 1e3, s0: 0.8, a1: 2e3, s1: 0.9, len: 0.5)
        XCTAssertTrue(g > 0.8 && g < 0.9 && c < 1e-100, "\(g) \(c)")
    }

    /// Exponential absorption, constant source: exact at any step.
    func testExponentialAtmosphereIsExact() {
        let (a0, k, l) = (5.0, 3.0, 1.0)
        let tau = a0 / k * (1.0 - exp(-k * l))
        let g = slab(3, l, { x in a0 * exp(-k * x) }, { _ in 1.0 }).1

        XCTAssertLessThan(abs(g - (1.0 - exp(-tau))), 1e-12, "\(g)")
    }

    func testTauLimitedStepCapsOpticalDepth() {
        XCTAssertEqual(Transfer.tauLimitedStep(1.0, alpha: 0.0, maxDtau: 0.5, floor: 0.01), 1.0)
        XCTAssertLessThan(abs(Transfer.tauLimitedStep(1.0, alpha: 10.0, maxDtau: 0.5, floor: 0.01) - 0.05), 1e-12)
        XCTAssertEqual(Transfer.tauLimitedStep(1.0, alpha: 1e6, maxDtau: 0.5, floor: 0.01), 0.01)
    }
}
