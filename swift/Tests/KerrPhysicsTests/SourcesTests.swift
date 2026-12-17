// Ported from the tests in ../src/sources.rs (all at q = 0), plus the Reissner–Nordström shadow.
import XCTest
import KerrPhysics

final class SourcesTests: XCTestCase {
    /// θ_g for the EHT's own numbers: M87* 6.5e9 suns at 16.8 Mpc is 3.8 µas
    /// (paper VI); Sgr A* 4.0e6 suns at 8.15 kpc is 4.8 µas (2022 paper I).
    func testThetaGMatchesTheEHTPapers() {
        let m87 = Sources.thetaGUas(massSuns: 6.5e9, distancePc: 16.8e6)
        let sgr = Sources.thetaGUas(massSuns: 4.0e6, distancePc: 8150.0)

        XCTAssertLessThan(abs(m87 - 3.8), 0.03, "\(m87)")
        XCTAssertLessThan(abs(sgr - 4.8), 0.08, "\(sgr)")
    }

    /// The presets' shadows against the measured rings. The EHT ring is the emission
    /// around the shadow, about 0–15% larger in its simulation library (paper VI),
    /// so the critical curve must sit within that band of the measured diameter.
    func testPresetShadowsFitTheEHTRings() {
        for s in Sources.all {
            guard let (ring, _) = s.ring else { continue }

            let d = Sources.shadowDiameter(spin: s.spin.v, inclDeg: s.incl.v) * Sources.thetaGUas(massSuns: s.mass.v, distancePc: s.distance.v)
            let ratio = ring / d

            XCTAssertTrue(ratio > 0.9 && ratio < 1.2, "\(s.name): \(ratio)")
        }
    }

    /// At a = 0 the shadow is a circle of diameter 2√27 M from any angle.
    func testSchwarzschildShadowDiameter() {
        for i in [5.0, 45.0, 90.0] {
            let d = Sources.shadowDiameter(spin: 0.0, inclDeg: i)
            XCTAssertLessThan(abs(d - 2.0 * 27.0.squareRoot()), 1e-3, "\(d)")
        }
    }

    // MARK: - Charge

    /// Reissner–Nordström: a circle of diameter 2 r_ph²/√(r_ph² − 2r_ph + q²),
    /// r_ph = (3 + √(9 − 8q²))/2, from any angle (4 M at q = 1).
    func testReissnerNordstromShadowDiameter() {
        for q in [0.3, 0.7, 1.0] {
            let rph = (3.0 + (9.0 - 8.0 * q * q).squareRoot()) / 2.0
            let want = 2.0 * rph * rph / (rph * rph - 2.0 * rph + q * q).squareRoot()

            for i in [5.0, 45.0, 90.0] {
                let d = Sources.shadowDiameter(spin: 0.0, inclDeg: i, q: q)
                XCTAssertLessThan(abs(d - want), 1e-3, "q \(q) i \(i): \(d) vs \(want)")
            }
        }

        XCTAssertLessThan(abs(Sources.shadowDiameter(spin: 0.0, inclDeg: 30.0, q: 1.0) - 8.0), 1e-3)
    }

    /// Charge shrinks the shadow at fixed spin, and the settings carry it.
    func testChargeShrinksPresetShadowsAndReachesSettings() {
        for s in Sources.all where s.ring != nil {
            let d0 = Sources.shadowDiameter(spin: s.spin.v, inclDeg: s.incl.v)
            let q = 0.9 * (1.0 - s.spin.v * s.spin.v).squareRoot()
            let d1 = Sources.shadowDiameter(spin: s.spin.v, inclDeg: s.incl.v, q: q)

            XCTAssertLessThan(d1, d0, s.name)
        }

        let cyg = Sources.all.first { $0.name == "Cyg X-1" }!
        let set0 = Dictionary(uniqueKeysWithValues: Sources.rendererSettings(cyg, eht: false))
        let set1 = Dictionary(uniqueKeysWithValues: Sources.rendererSettings(cyg, eht: false, q: 0.05))

        XCTAssertEqual(set0["charge"], 0.0)
        XCTAssertEqual(set1["charge"], 0.05)
        XCTAssertEqual(set0["temp"], min(Kerr.diskPeakTemperature(a: 0.998, mSun: 21.2, mdotEdd: 0.02, j: Kerr.defaultTorque), 1e6))
        XCTAssertEqual(set1["temp"], min(Kerr.diskPeakTemperature(a: 0.998, q: 0.05, mSun: 21.2, mdotEdd: 0.02, j: Kerr.defaultTorque), 1e6))
    }
}
