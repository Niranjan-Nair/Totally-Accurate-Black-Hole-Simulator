import XCTest
@testable import KerrPhysics

final class WindTests: XCTestCase {
    // r_sph = ½ Ṁc²/L_Edd: at Eddington's rate (Ṁc² = L_Edd/η) it is ½/η r_g, inside nothing for η ≈ 0.1 … 0.3
    func testSpherization() {
        let m = 1e8, sup = Accretion.eddingtonRate(mSun: m) * 10   // Ṁc² = 100 L_Edd (ṁ in units of L_Edd/0.1c²)
        XCTAssertEqual(Wind.spherization(supply: sup, mSun: m), 50, accuracy: 0.5)

        // a quasar at about a tenth of Eddington's luminosity has no wind: r_sph lies inside its ISCO
        let q = Accretion.supply(forEddington: 0.1, mSun: m, a: 0.9)

        XCTAssertLessThan(Wind.spherization(supply: q, mSun: m), Kerr.isco(a: 0.9))
        XCTAssertEqual(Wind.depth(supply: q, mSun: m, rIn: Kerr.isco(a: 0.9), hr: 0.2), 0)

        // all of the gas blown off by r_sph but what reaches the hole, r_in / r_sph
        XCTAssertEqual(Wind.lost(1e9, rIn: 3, rSph: 60), 57.0 / 60, accuracy: 1e-12)
    }

    // Its Thomson depth beyond r_sph: N₀ σ_T r_g (1 − r_in/r_sph) / r_sph, of order 10 ṁ (r_g/r_sph)(c/v)/Ω-ish: independent of the mass
    func testDepth() {
        for sup in [10.0, 30.0, 100.0] {
            let a = Wind.depth(supply: sup, mSun: 1e8, rIn: 2.32, hr: 0.3), b = Wind.depth(supply: sup * 10, mSun: 1e9, rIn: 2.32, hr: 0.3)

            XCTAssertEqual(a, b, accuracy: 1e-6 * a)   // (Ṁ/M the same: the same wind)
            print(String(format: "wind: 10⁸ Suns fed %.0f Suns/yr: r_sph %.0f M, v %.2f c, Thomson depth beyond it %.2f", sup, Wind.spherization(supply: sup, mSun: 1e8), Wind.speed(rSph: Wind.spherization(supply: sup, mSun: 1e8)), a))
        }
    }

    // The photosphere grows as ṁ^{3/2} (Poutanen et al. 2007)
    func testPhotosphere() {
        let m = 1e8, rIn = 2.32, L = 5e46
        let a = Wind.photosphere(supply: 100, mSun: m, rIn: rIn, hr: 0.3, luminosity: L)!, b = Wind.photosphere(supply: 400, mSun: m, rIn: rIn, hr: 0.3, luminosity: L)!

        XCTAssertEqual(log(b.r / a.r) / log(4.0), 1.5, accuracy: 0.03)
        XCTAssertLessThan(b.T, a.T)
        print(String(format: "wind photosphere, 10⁸ Suns: 100 Suns/yr → %.0f M at %.0f K; 400 → %.0f M at %.0f K", a.r, a.T, b.r, b.T))
    }
}
