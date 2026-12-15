import XCTest
@testable import KerrPhysics

final class LamppostTests: XCTestCase {
    /// Every photon has one fate; far from the hole the source sees the disc as flat space would (R → 1 for a large disc);
    /// and light bending drives R up as the source comes down towards a fast-spinning hole (Dauser et al. 2016, fig. 2)
    func testSharesAndReflectionFraction() {
        let high = Lamppost(h: 100, a: 0, rOut: 1e5, nMu: 200)

        XCTAssertEqual(high.toDisc + high.toHole + high.escaped, 1, accuracy: 1e-12)
        XCTAssertEqual(high.reflectionFraction, 1, accuracy: 0.08)

        var last = 0.0

        for h in [20.0, 10.0, 5.0, 3.0, 2.0] {
            let l = Lamppost(h: h, a: 0.998, nMu: 400)

            print(String(format: "lamppost a 0.998 h %.0f: disc %.3f hole %.3f escaped %.3f R %.2f", h, l.toDisc, l.toHole, l.escaped, l.reflectionFraction))
            XCTAssertGreaterThan(l.reflectionFraction, last)
            last = l.reflectionFraction
        }

        XCTAssertGreaterThan(last, 2)
    }
}
