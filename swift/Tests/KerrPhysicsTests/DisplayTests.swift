// Ported from the tests in src/display.rs.
import XCTest
@testable import KerrPhysics

final class DisplayTests: XCTestCase {
    /// About a tenth of the light is scattered more than 0.1° out by a young eye
    /// … to 30°, and the integral matches a direct sum.
    func testCieScatterTotal() {
        let total = Display.scatteredBetween(0.1, 30.0)
        let deg = Double.pi / 180.0
        let k = deg * deg
        let n = 200_000
        var direct = 0.0

        for i in 0..<n {
            let t = 0.1 * pow(300.0, (Double(i) + 0.5) / Double(n))
            let dt = t * log(300.0) / Double(n)

            direct += Display.ciePSF(t) * 2.0 * Double.pi * t * dt * k
        }

        XCTAssertLessThan(abs(total / direct - 1.0), 1e-6, "\(total) \(direct)")
        XCTAssertTrue(total > 0.15 && total < 0.35, "\(total)")
    }

    /// The same view at different sizes and fields of view puts the same light at
    /// the same angle: the light the pyramid spreads beyond 1°, 3° and 10° (each
    /// level spread evenly in log angle over its octave) follows the eye's to
    /// within the quantisation of one octave.
    func testGlareIsFixedInVisualAngle() {
        let beyond = { (fov: Double, h: Double, a: Double) -> Double in
            let px = fov / h // degrees per pixel (small-angle)
            let w = Display.glareWeights(px, levels: Display.levelsFor(px))
            let n = w.count

            return w.enumerated().map { k, w in
                let r = Display.levelRadiusPx(k) * px
                let f = min(max(log(r / a) / log(2.0), 0.0), 1.0)
                return w * (k + 1 == n && a < r ? 1.0 : f)
            }.reduce(0, +)
        }

        for a in [1.0, 3.0, 10.0] {
            let eye = Display.scatteredBetween(a, 30.0)

            for (fov, h) in [(55.0, 850.0), (30.0, 850.0), (90.0, 850.0), (55.0, 425.0), (55.0, 1700.0), (20.0, 2000.0)] {
                let got = beyond(fov, h, a)
                XCTAssertLessThan(abs(log(got / eye)), 0.5, "fov \(fov) h \(h) beyond \(a)°: \(got) vs eye \(eye)")
            }
        }
    }
}
