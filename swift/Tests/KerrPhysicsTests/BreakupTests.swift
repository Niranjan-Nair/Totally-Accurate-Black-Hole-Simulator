import XCTest
import simd
@testable import KerrPhysics

final class BreakupTests: XCTestCase {
    // Let go from rest at r₀ outside an uncharged, unspinning hole, the pieces' drift is known exactly: along the fall the separation is
    // ∂r/∂r₀ at the same proper time, across it r/r₀ (neighbours on radial falls). The fall itself is the cycloid
    // r = ½r₀(1 + cos η), τ = √(r₀³/8)(η + sin η)
    func testDriftInARadialFall() {
        let r0 = 12.0, n = 4000

        func radius(_ r0: Double, at tau: Double) -> Double {
            var eta = 1.0
            for _ in 0..<60 { eta -= (eta + sin(eta) - tau / (r0 * r0 * r0 / 8).squareRoot()) / (1 + cos(eta)) }

            return 0.5 * r0 * (1 + cos(eta))
        }

        func tide(_ r: Double) -> simd_double3x3 { simd_double3x3(diagonal: SIMD3(1, 1, -2) / (r * r * r)) }

        let eta = acos(2 * 2.0 / r0 - 1), end = (r0 * r0 * r0 / 8).squareRoot() * (eta + sin(eta)), h = end / Double(n)
        var d = Breakup.Drift()

        for i in 0..<n {
            let a = i == 0 ? r0 : radius(r0, at: Double(i) * h)
            d.step(tide(a), tide(radius(r0, at: Double(i + 1) * h)), h)
        }

        let along = (radius(r0 + 1e-4, at: end) - radius(r0 - 1e-4, at: end)) / 2e-4

        XCTAssertEqual(d.place[0][0], 2 / r0, accuracy: 1e-5)
        XCTAssertEqual(d.place[2][2], along, accuracy: 1e-4 * along)
        XCTAssertEqual(d.place[0][2], 0, accuracy: 1e-12)
        print(String(format: "let go at 12 M: at the horizon %.3f times as long, %.3f as wide", along, 2 / r0))
    }

    // It breaks at r = (GMρR²/S)^⅓ in a radial fall: some 240 km from ten Suns, and inside the horizon beyond some 230 Suns
    func testWhereItBreaks() {
        func at(_ m: Double) -> Double { pow(2 / Breakup.limit(size: Breakup.radius, mSun: m), 1.0 / 3) }

        XCTAssertEqual(at(10) * 14.766, pow(1.32712e21 * 850 * 0.0016 / 1.3e5, 1.0 / 3) / 1000, accuracy: 0.5)
        XCTAssertGreaterThan(at(200), 2)
        XCTAssertLessThan(at(260), 2)
        XCTAssertEqual(Breakup.limit(size: 0.02, mSun: 10), 4 * Breakup.limit(size: 0.04, mSun: 10), accuracy: 1e-12)
    }
}
