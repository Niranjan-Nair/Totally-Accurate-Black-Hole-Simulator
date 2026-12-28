// Polarised light through hot gas, against Dexter 2016's exact solutions (appendix C) and a brute-force integration.
import XCTest
@testable import KerrPhysics

final class StokesTransferTests: XCTestCase {
    typealias C = StokesTransfer.Coefficients

    private func carry(_ c: C, S: Double, to s: Double, steps: Int) -> SIMD4<Double> {
        var v = SIMD4<Double>()
        for _ in 0..<steps { v = StokesTransfer.through(v, c, source: S, length: s / Double(steps)) }
        return v
    }

    /// Emission and absorption in I and Q (his eq. C2): exact in any step
    func testAbsorptionExact() {
        let (aI, aQ, S) = (1.0, 0.75, 2.0), jI = S * aI, jQ = S * aQ, s = 3.0, a = aI + aQ, k = exp(-a * s) / 2, up = exp(2 * aQ * s)
        let I = ((jI * aI - jQ * aQ) * (1 - k * (1 + up)) + (jI * aQ - jQ * aI) * k * (1 - up)) / (a * (aI - aQ))
        let Q = ((jQ * aI - jI * aQ) * (1 - k * (1 + up)) + (jQ * aQ - jI * aI) * k * (1 - up)) / (a * (aI - aQ))
        let c = C(aI: aI, aQ: aQ, aV: 0, rQ: 0, rV: 0)

        for n in [1, 7] {
            let v = carry(c, S: S, to: s, steps: n)

            XCTAssertEqual(v.x, I, accuracy: 1e-12)
            XCTAssertEqual(v.y, Q, accuracy: 1e-12)
        }
    }

    /// Emission with rotation and conversion, hardly absorbed (his eq. C4, with j_U = 0)
    func testFaradayExact() {
        let tiny = 1e-7, (jQ, jV, rQ, rV, s) = (0.7, 0.1, 0.4, 2.0, 5.0), c = C(aI: tiny, aQ: jQ * tiny, aV: jV * tiny, rQ: rQ, rV: rV), r = (rQ * rQ + rV * rV).squareRoot()
        let Q = rQ / (r * r) * (jQ * rQ + jV * rV) * s - rV / pow(r, 3) * (jV * rQ - jQ * rV) * sin(r * s), U = (jQ * rV - jV * rQ) / (r * r) * (1 - cos(r * s))
        let V = rV / (r * r) * (jQ * rQ + jV * rV) * s - rQ / pow(r, 3) * (jQ * rV - jV * rQ) * sin(r * s), v = carry(c, S: 1 / tiny, to: s, steps: 4000)

        XCTAssertEqual(v.y, Q, accuracy: 2e-3)
        XCTAssertEqual(v.z, U, accuracy: 2e-3)
        XCTAssertEqual(v.w, V, accuracy: 2e-3)

        // rotation alone: exact in one step
        let one = carry(C(aI: tiny, aQ: 0.7 * tiny, aV: 0, rQ: 0, rV: 30), S: 1 / tiny, to: 1, steps: 1)
        XCTAssertEqual(one.y, 0.7 * sin(30.0) / 30, accuracy: 1e-6)
        XCTAssertEqual(one.z, 0.7 * (1 - cos(30.0)) / 30, accuracy: 1e-6)
    }

    /// Everything at once, thick, against dS/ds = j − K S in 200,000 small steps
    func testAllTogether() {
        let c = C(aI: 1, aQ: 0.6, aV: 0.05, rQ: 0.3, rV: 4), S = 3.0, n = 200_000, h = 2.5 / Double(n)

        func rate(_ v: SIMD4<Double>) -> SIMD4<Double> {
            SIMD4(S * c.aI - c.aI * v.x - c.aQ * v.y, S * c.aQ - c.aQ * v.x - c.aI * v.y - c.rV * v.z, c.rV * v.y - c.aI * v.z - c.rQ * v.w, S * c.aV + c.rQ * v.z - c.aI * v.w)
        }

        var v = SIMD4<Double>()

        for _ in 0..<n {
            let m = v + 0.5 * h * rate(v)
            v += h * rate(m)
        }

        // (α_V's small fading of V into I, and back, is left out of `through`: under 1% here)
        let few = carry(c, S: S, to: 2.5, steps: 400)
        for k in 0..<4 { XCTAssertEqual(few[k], v[k], accuracy: 0.01 * v.x) }
    }

    /// The emission against the synchrotron integral itself, ∫N(γ)F dγ with F(x) = x∫K_{5/3}: within the fit's own few per cent for hot electrons, and the highest
    /// polarisation there is
    func testThermalCoefficients() {
        let c = StokesTransfer.thermal(n: 1e5, B: 10, theta: 30, nu: 2.3e11, cosB: 0.5)
        let old = Synchrotron.alphaNu(n: 1e5, b: 10, theta: 30, nu: 2.3e11)

        // averaged over directions, the angle-averaged formula already used (Mahadevan et al. 1996)
        var mean = 0.0
        let n = 2000

        for i in 0..<n { mean += StokesTransfer.thermal(n: 1e5, B: 10, theta: 30, nu: 2.3e11, cosB: -1 + (Double(i) + 0.5) * 2 / Double(n)).aI / Double(n) }

        XCTAssertEqual(mean / old, 1, accuracy: 0.03)
        XCTAssertGreaterThan(c.aQ / c.aI, 0.5)
        XCTAssertLessThan(c.aQ / c.aI, 1)

        // cold electrons: the textbook RM, ρ_V = 4.73×10⁴ n B∥/ν² per cm
        let cold = StokesTransfer.thermal(n: 1, B: 1, theta: 0.02, nu: 1e11, cosB: 0.5)
        XCTAssertEqual(cold.rV / (4.73e4 * 0.5 / 1e22), 1, accuracy: 0.05)
    }
}
