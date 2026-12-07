import XCTest
@testable import KerrPhysics

final class AccretionTests: XCTestCase {
    func testEddington() {
        // 4πGM m_p c / σ_T = 1.26 × 10³⁸ erg/s per M☉ for hydrogen
        XCTAssertEqual(Accretion.eddingtonLuminosity(mSun: 1) / 1.26e38, 1, accuracy: 0.01)
        // Ṁ_Edd = L_Edd / 0.1c² ≈ 2.2 M☉/yr for 10⁸ M☉
        XCTAssertEqual(Accretion.eddingtonRate(mSun: 1e8), 2.22, accuracy: 0.03)
    }

    func testThinDiscWhenFedFast() {
        let s = Accretion.state(supply: 1, mSun: 1e8, a: 0.9)
        XCTAssertTrue(s.thinDisc); XCTAssertFalse(s.hotFlow)
        XCTAssertEqual(s.truncation, Kerr.isco(a: 0.9), accuracy: 1e-9)
        XCTAssertEqual(s.efficiency, Kerr.efficiency(a: 0.9, j: 0), accuracy: 1e-12)   // Novikov–Thorne: 15.6% at a = 0.9
        XCTAssertEqual(s.efficiency, 0.156, accuracy: 0.002)
    }

    func testStateChangeWhereBinariesChange() {
        // the luminosity at the last thin-disc ṁ: between 1% and 4% of Eddington (Maccarone 2003), for spins up to 0.9; it scales
        // with the efficiency, so a near-maximal spin changes state brighter (8.7% at 0.998)
        for a in [0.0, 0.5, 0.9] {
            let crit = Accretion.criticalRate(r: Kerr.isco(a: a))
            let m = 10.0, sup = crit * Accretion.eddingtonRate(mSun: m)
            let s = Accretion.state(supply: sup * 1.0001, mSun: m, a: a)
            XCTAssertFalse(s.hotFlow, "a = \(a)")
            XCTAssert(s.eddington > 0.01 && s.eddington < 0.05, "a = \(a): L/L_Edd = \(s.eddington)")
            let below = Accretion.state(supply: sup * 0.9999, mSun: m, a: a)
            XCTAssertTrue(below.hotFlow)
        }
    }

    func testTruncationRecedesAsSupplyFalls() {
        var last = 0.0
        for e in stride(from: -2.5, through: -7.0, by: -0.5) {
            let s = Accretion.state(supply: pow(10, e), mSun: 10, a: 0.5)
            XCTAssertGreaterThanOrEqual(s.truncation, last); last = s.truncation
            if s.hotFlow { XCTAssertLessThan(s.efficiency, Kerr.efficiency(a: 0.5, j: 0)) }   // a hot flow wastes its heat
        }
        XCTAssertEqual(Accretion.state(supply: 1e-9, mSun: 4e6, a: 0.5, rOut: 1000).truncation, .infinity)   // Sgr A*-like: no thin disc
    }

    func testSupplyRoundTrip() {
        let sup = Accretion.supply(forEddington: 0.3, mSun: 1e9, a: 0.7)
        XCTAssertEqual(Accretion.state(supply: sup, mSun: 1e9, a: 0.7).eddington, 0.3, accuracy: 1e-9)
    }

    func testThickness() {
        // radiation pressure: H = 1.5 (Ṁc²/L_Edd) J r_g, so at ṁ = 0.1 (Ṁc² = L_Edd) around a = 0 (r_in = 6) H/R peaks at 1.5/3/13.5 = 0.037
        let s = Accretion.state(supply: 0.1 * Accretion.eddingtonRate(mSun: 1e8), mSun: 1e8, a: 0)
        XCTAssertEqual(Accretion.thickness(s, a: 0), 1.5 / 3 / 13.5, accuracy: 1e-9)
        // independent of the mass; thicker as it is fed faster; a floor when faint, a cap near Eddington
        let t = Accretion.state(supply: 0.1 * Accretion.eddingtonRate(mSun: 10), mSun: 10, a: 0)
        XCTAssertEqual(Accretion.thickness(t, a: 0), Accretion.thickness(s, a: 0), accuracy: 1e-12)
        XCTAssertEqual(Accretion.thickness(Accretion.state(supply: 1e-4, mSun: 1e8, a: 0), a: 0), 0.005)
        XCTAssertEqual(Accretion.thickness(Accretion.state(supply: 100, mSun: 1e8, a: 0), a: 0), 0.3)
    }

    func testHotDensityMatchesEHTFits() {
        // The density at 10 M the EHT presets use (from GRMHD fits to the images) against what the self-similar ADAF gives for the
        // accretion rates measured for them, M87* ~ 3×10⁻⁴ M☉/yr (EHT 2019 paper V: 10⁻⁴–10⁻³), Sgr A* ~ 10⁻⁸ M☉/yr (EHT 2022 paper V:
        // 5×10⁻⁹–2×10⁻⁸): within a factor of 10 (the fits' ne0 sets n at 1 M, as r^−1.1)
        for (m, supply, ne0) in [(6.5e9, 3e-4, 1e6), (4.0e6, 1e-8, 3e7)] {
            let mdot = supply / Accretion.eddingtonRate(mSun: m)
            let fit = ne0 * pow(10, -1.1), adaf = Accretion.hotDensity(mdot: mdot, mSun: m, r: 10)
            XCTAssert(adaf / fit > 0.1 && adaf / fit < 10, "M = \(m): ADAF \(adaf), fit \(fit)")
        }
    }

    func testEddingtonLimited() {
        // ten times the supply a Novikov–Thorne disc needs to shine at L_Edd gives 1 + ln 10 = 3.3 L_Edd, not 10
        let sup = Accretion.supply(forEddington: 1, mSun: 1e8, a: 0.5)
        XCTAssertEqual(Accretion.state(supply: 10 * sup, mSun: 1e8, a: 0.5).eddington, 1 + log(10.0), accuracy: 1e-9)
        XCTAssertEqual(Accretion.state(supply: 0.5 * sup, mSun: 1e8, a: 0.5).eddington, 0.5, accuracy: 1e-9)   // below: untouched
    }
}
