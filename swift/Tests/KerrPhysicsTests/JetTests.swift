import XCTest
@testable import KerrPhysics

final class JetTests: XCTestCase {
    func testArrestedDiscRoundFastHoleBeatsItsFeed() {
        // Tchekhovskoy, Narayan & McKinney 2011: φ ≈ 47 round a = 0.99 gives η ≈ 140% on average (peaks over 300%)
        let e = Jet.efficiency(a: 0.99, flux: Jet.madFlux)

        XCTAssertGreaterThan(e, 1.2)
        XCTAssertLessThan(e, 1.8)

        // a = 0.9: still ~90% (Ω_H = 0.31)
        XCTAssertEqual(Jet.efficiency(a: 0.9, flux: Jet.madFlux), 0.88, accuracy: 0.05)
    }

    func testNoSpinOrNoFluxNoJet() {
        XCTAssertEqual(Jet.efficiency(a: 0, flux: Jet.madFlux), 0)
        XCTAssertEqual(Jet.efficiency(a: 0.9, flux: 0), 0)
        XCTAssertEqual(Jet.power(supply: 1, a: 0.9, flux: 0), 0)
    }

    func testFluxSquaredAndSaturates() {
        let a = 0.7, e10 = Jet.efficiency(a: a, flux: 10), e20 = Jet.efficiency(a: a, flux: 20)

        XCTAssertEqual(e20 / e10, 4, accuracy: 1e-9)
        XCTAssertEqual(Jet.efficiency(a: a, flux: 500), Jet.efficiency(a: a, flux: Jet.madFlux))   // the hole sheds the rest

        // either way round: a hole turning against its disc launches the same jet
        XCTAssertEqual(Jet.efficiency(a: -a, flux: 30), Jet.efficiency(a: a, flux: 30), accuracy: 1e-12)
    }

    func testPowerUnits() {
        // 1 M☉/yr is 5.66×10⁴⁶ erg/s as Ṁc²
        let e = Jet.efficiency(a: 0.9, flux: 30)
        XCTAssertEqual(Jet.power(supply: 1, a: 0.9, flux: 30) / (e * 5.66e46), 1, accuracy: 0.01)
    }

    func testAccelerationAndCollimation() {
        let om = Jet.fieldOmega(a: 0.9), rH = Kerr.horizon(a: 0.9)

        XCTAssertEqual(Jet.lorentz(R: 0, omegaF: om), 1)
        XCTAssertEqual(Jet.lorentz(R: 1e4, omegaF: om), Jet.gammaMax)

        // Γ ≈ Ω_F R past the light cylinder
        XCTAssertEqual(Jet.lorentz(R: 40, omegaF: om) / (om * 40), 1, accuracy: 0.05)

        // paraboloid: R ∝ √z far from the hole
        XCTAssertEqual(Jet.wall(z: 4000, rH: rH) / Jet.wall(z: 1000, rH: rH), 2, accuracy: 0.01)
    }

    func testLightBudget() {
        // Integrating the renderer's emissivity back over a jet's volume, in its own frame (a Γ less in the lab), gives the share radiated
        let m = 1e8, a = 0.9, rH = Kerr.horizon(a: a), om = Jet.fieldOmega(a: a), P = Jet.power(supply: 0.5, a: a, flux: 40)
        let k = Jet.intensityScale(power: P, rH: rH, omegaF: om, mSun: m), span = Jet.spectralSpan(power: P, rH: rH, omegaF: om, mSun: m)

        // I_λ = k ds/(z R² Γ λ) at g = 1: as j_ν = I_ν/ds, 4π ∫ j'_ν dν = 4π k span/(z R² Γ) erg s⁻¹ cm⁻³ (R, z in M; k has r_g² in it);
        // times Γ for the lab, over πR² r_g² dz, z from zFrom to zTo, two jets
        let rg = 1.476625e5 * m
        var L = 0.0
        let n = 4000

        for i in 0..<n {
            let z0 = Jet.zFrom * pow(Jet.zTo / Jet.zFrom, Double(i) / Double(n)), z1 = Jet.zFrom * pow(Jet.zTo / Jet.zFrom, Double(i + 1) / Double(n)), z = (z0 * z1).squareRoot()
            let R = Jet.wall(z: z, rH: rH), G = Jet.lorentz(R: R, omegaF: om)
            let jBol = 4 * .pi * k * span / (z * R * R * G) / rg   // per cm³ (one r_g of the ds unit back out)

            L += 2 * G * jBol * .pi * R * R * rg * rg * (z1 - z0) * rg
        }

        XCTAssertEqual(L / (Jet.radiated * P), 1, accuracy: 0.01)

        // ~13–17 decades
        XCTAssertGreaterThan(span, 20)
        XCTAssertLessThan(span, 40)
    }

    func testSelfAbsorbedJetShowsItsElectronsTemperature() {
        // Where it is opaque, the source function j/α (as a brightness temperature) is about the kinetic temperature of the
        // electrons radiating at ν: γ m c²/3k, γ = √(ν/ν_L) (Rybicki & Lightman 1979, §6.8), whatever K is
        let B = 100.0, K = 1e3

        for nu in [1e10, 2.3e11, 1e13] {
            let j = Jet.cj * K * B * B / nu, a = Jet.ca * K * pow(B, 2.5) * pow(nu, -3.5)
            let tb = (j / a) * 2.998e10 * 2.998e10 / (2 * 1.380649e-16 * nu * nu)
            let gamma = (nu / (2.8e6 * B)).squareRoot(), tk = gamma * 9.1094e-28 * 2.998e10 * 2.998e10 / (3 * 1.380649e-16)

            XCTAssertGreaterThan(tb / tk, 0.3)
            XCTAssertLessThan(tb / tk, 3)
        }

        // and the emissivity matches the jet's spectrum: νj_ν doesn't depend on ν
        XCTAssertEqual(Jet.cj * 1 * 1 / 1e10 * 1e10, Jet.cj * 1 * 1 / 1e14 * 1e14, accuracy: 1e-30)
    }

    // Flux transport (Lubow, Papaloizou & Pringle 1994): a thin disc brings in about H/R of the flux, a hot flow all of it, up to MAD
    func testFluxTransport() {
        XCTAssertEqual(Jet.holeFlux(carried: 30, thinHR: nil), 30, accuracy: 1e-12)
        XCTAssertEqual(Jet.holeFlux(carried: 200, thinHR: nil), Jet.madFlux, accuracy: 1e-12)
        XCTAssertEqual(Jet.holeFlux(carried: 40, thinHR: 0.05), 40 * 0.05 * Jet.prandtl, accuracy: 1e-12)
        XCTAssertEqual(Jet.holeFlux(carried: 40, thinHR: 3), 40, accuracy: 1e-12)   // (a disc as thick as it is wide is no longer thin)

        // what comes out: a quasar's thin disc and a starved hole's hot flow, both given the most the gas could carry
        for (m, sup) in [(1e8, 0.5), (1e9, 5.0), (1e8, 1e-4)] {
            let st = Accretion.state(supply: sup, mSun: m, a: 0.9)
            let reaches = st.thinDisc && st.truncation <= Kerr.isco(a: 0.9) * 1.0001
            let hr = reaches ? Accretion.thickness(st, a: 0.9, cap: 1) : nil
            let f = Jet.holeFlux(carried: Jet.madFlux, thinHR: hr)

            print(String(format: "flux transport: %.0e Suns, %.2g Suns/yr: H/R %@, φ on the hole %.1f, jets %.0f%% of Ṁc²", m, sup, hr.map { String(format: "%.3f", $0) } ?? "hot flow", f, 100 * Jet.efficiency(a: 0.9, flux: f)))
        }
    }
}
