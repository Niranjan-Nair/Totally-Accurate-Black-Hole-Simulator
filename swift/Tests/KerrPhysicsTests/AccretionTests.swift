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

        XCTAssertTrue(s.thinDisc)
        XCTAssertFalse(s.hotFlow)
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

            XCTAssertGreaterThanOrEqual(s.truncation, last)
            last = s.truncation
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
        for (m, supply, ne0) in [(6.5e9, 3e-4, Sources.all[0].ne0), (4.0e6, 1e-8, Sources.all[1].ne0)] {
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

    func testRingStructure() {
        // Where radiation pressure and electron scattering rule (inner quasar disc), the solution must give H = 3κṀJ / 8πc exactly
        // (Shakura & Sunyaev 1973 zone A), whatever α
        let m = 1e8, sup = Accretion.supply(forEddington: 0.5, mSun: m, a: 0), rin = 6.0, r = 30.0
        let s = Accretion.ring(r: r, supply: sup, mSun: m, rIn: rin, alpha: 0.1)!
        let mdot = sup * 1.989e33 / 3.156e7, rg = 6.674e-8 * 1.989e33 * m / 8.988e20
        let H = 3 * 0.4 * mdot * (1 - (rin / r).squareRoot()) / (8 * Double.pi * 2.998e10)

        XCTAssertEqual(s.hr * r * rg / H, 1, accuracy: 0.03)

        // Far out, gas pressure and Kramers opacity (zone C): Σ ∝ R^−3/4 and H/R ∝ R^1/8 (Shakura & Sunyaev 1973)
        let a = Accretion.ring(r: 1e5, supply: 1e-9, mSun: 1, rIn: 6, alpha: 0.1)!, b = Accretion.ring(r: 1e6, supply: 1e-9, mSun: 1, rIn: 6, alpha: 0.1)!

        XCTAssertEqual(log10(b.sigma / a.sigma), -0.75, accuracy: 0.05)
        XCTAssertEqual(log10(b.hr / a.hr), 0.125, accuracy: 0.03)
    }

    func testQuasarDiscsTurnSelfGravitating() {
        // Goodman 2003: around 10⁸ M☉ at a good fraction of Eddington, Q = 1 at ~10³–10⁴ r_g; in r_g, nearer for heavier holes
        let r8 = Accretion.selfGravityRadius(supply: Accretion.supply(forEddington: 0.3, mSun: 1e8, a: 0.5), mSun: 1e8, a: 0.5)
        XCTAssert(r8 > 300 && r8 < 3e4, "\(r8)")
        let r9 = Accretion.selfGravityRadius(supply: Accretion.supply(forEddington: 0.3, mSun: 1e9, a: 0.5), mSun: 1e9, a: 0.5)

        XCTAssertLessThan(r9, r8)

        // a stellar-mass hole's disc never does, within 10⁷ M
        XCTAssertEqual(Accretion.selfGravityRadius(supply: Accretion.supply(forEddington: 0.3, mSun: 10, a: 0.5), mSun: 10, a: 0.5), .infinity)
    }

    // The corona's share falls as the disc brightens (Duras et al. 2020's K_X(λ) over a Γ = 2 spectrum from 0.1 to 200 keV)
    func testCoronaFraction() {
        XCTAssertEqual(Accretion.coronaFraction(eddington: 0.05), log(2000.0) / log(5.0) / (7.51 * 2), accuracy: 1e-12)   // (λ = b: K_X = 2a)
        let f = [0.01, 0.1, 1].map { Accretion.coronaFraction(eddington: $0) }

        XCTAssertEqual(f[0], 0.46, accuracy: 0.01)
        XCTAssertEqual(f[1], 0.25, accuracy: 0.01)
        XCTAssertEqual(f[2], 0.087, accuracy: 0.005)
        XCTAssertGreaterThan(Accretion.coronaHeating(eddington: 0.01), Accretion.coronaHeating(eddington: 1))
        print(String(format: "corona heats the disc: %.0f%% at λ 0.01, %.0f%% at 0.1, %.0f%% at 1", 100 * Accretion.coronaHeating(eddington: 0.01), 100 * Accretion.coronaHeating(eddington: 0.1), 100 * Accretion.coronaHeating(eddington: 1)))
    }
}
