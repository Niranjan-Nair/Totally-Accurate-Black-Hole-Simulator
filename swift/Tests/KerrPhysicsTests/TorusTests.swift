// The resting torus the hot gas starts from (Fishbone & Moncrief 1976), against the equation of relativistic equilibrium itself.
import XCTest
@testable import KerrPhysics

final class TorusTests: XCTestCase {
    /// ∂P/∂x = ½(ρ + u + P) u^α u^β ∂g_αβ/∂x along r and θ, by differences, for spinning, backwards-spinning and charged holes
    func testEquilibrium() {
        for (a, q, inner, peak) in [(0.94, 0.0, 20.0, 42.0), (-0.5, 0, 20, 42), (0.5, 0.6, 12, 25), (0.9375, 0, 6, 12)] {
            let torus = Torus(a: a, q: q, inner: inner, peak: peak, gamma: 13.0 / 9)

            func g(_ r: Double, _ th: Double) -> (Double, Double, Double) {   // g_tt, g_tφ, g_φφ
                let s2 = sin(th) * sin(th), S = r * r + a * a * cos(th) * cos(th), z = (2 * r - q * q) / S
                return (-(1 - z), -a * z * s2, s2 * (r * r + a * a + a * a * z * s2))
            }

            for (r, th) in [(1.1 * peak, 1.4), (peak, .pi / 2), (0.8 * peak, 1.5), (1.4 * peak, 1.25)] {
                guard let f = torus.gas(r: r, sin: sin(th)) else { return XCTFail("no gas at \(r), \(th)") }

                let (tt, tp, pp) = g(r, th)
                XCTAssertEqual(f.ut * f.ut * tt + 2 * f.ut * f.uphi * tp + f.uphi * f.uphi * pp, -1, accuracy: 1e-10)

                for (dr, dth) in [(1e-4 * r, 0.0), (0, 1e-4)] {
                    let up = torus.gas(r: r + dr, sin: sin(th + dth))!, down = torus.gas(r: r - dr, sin: sin(th - dth))!, hi = g(r + dr, th + dth), lo = g(r - dr, th - dth)
                    let push = (up.u - down.u) * (4.0 / 9), w = f.rho + f.u * 13 / 9
                    let pull = 0.5 * w * (f.ut * f.ut * (hi.0 - lo.0) + 2 * f.ut * f.uphi * (hi.1 - lo.1) + f.uphi * f.uphi * (hi.2 - lo.2))

                    XCTAssertEqual(push, pull, accuracy: 1e-5 * w * f.ut * f.ut * 1e-2)
                }
            }
        }
    }
}
