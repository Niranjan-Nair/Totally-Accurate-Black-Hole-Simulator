import XCTest
@testable import KerrPhysics

final class DiscSpectrumTests: XCTestCase {
    /// The spectrum holds the disc's light: ∫ L_ν dν = ∫ 2F dA over the same rings (the black bodies lose nothing and add nothing).
    func testSpectrumIntegratesToTheDiscsLight() {
        let (m, a, sup) = (1e8, 0.9, 0.5)
        let rOut = 1e4
        var total = 0.0
        let lo = log(1e11), hi = log(1e18), n = 1400, dl = (hi - lo) / Double(n)

        for i in 0..<n {
            let nu = exp(lo + (Double(i) + 0.5) * dl)
            total += Accretion.discLnu(nu, supply: sup, mSun: m, a: a, rOut: rOut) * nu * dl
        }

        let s = Accretion.state(supply: sup, mSun: m, a: a)
        let rg = 6.674e-8 * m * 1.989e33 / (2.998e10 * 2.998e10)
        var flux = 0.0
        let k = 4000, dr = log(rOut / s.truncation) / Double(k)

        for i in 0..<k {
            let r = s.truncation * exp((Double(i) + 0.5) * dr), R = r * rg
            flux += 2 * Accretion.surfaceFlux(r, s: s, supply: sup, mSun: m, a: a, q: 0, j: 0) * 2 * .pi * R * R * dr
        }

        XCTAssertEqual(total / flux, 1, accuracy: 0.01)

        // and (flat space, so not exactly) close to the luminosity the state gives: the Newtonian areas and the light lost beyond rOut
        XCTAssertEqual(flux / s.luminosity, 1, accuracy: 0.25)
    }

    /// Between the inner and outer rings' peaks the sum of black bodies rises as ν^⅓ (Shakura & Sunyaev 1973; Lynden-Bell 1969)
    func testOneThirdSlope() {
        let (m, a, sup) = (1e8, 0.0, 0.5)
        let f = { (nu: Double) in Accretion.discLnu(nu, supply: sup, mSun: m, a: a, rOut: 1e6) }
        let n1 = 3e12, n2 = 3e13   // far below the inner peak (~10¹⁶ Hz), far above the outer's (~10¹¹)
        let slope = log(f(n2) / f(n1)) / log(n2 / n1)

        XCTAssertEqual(slope, 1.0 / 3.0, accuracy: 0.04)
    }

    /// Brighter with more gas: each doubling of the supply makes the disc brighter in the blue, and no gas gives no disc
    func testMagnitudeFollowsSupply() {
        let m1 = Accretion.absoluteMagnitude(supply: 0.1, mSun: 1e8, a: 0.9), m2 = Accretion.absoluteMagnitude(supply: 1, mSun: 1e8, a: 0.9)

        XCTAssertLessThan(m2, m1 - 1)   // (L_ν ∝ Ṁ^⅔ on the ν^⅓ part: 2.5 · ⅔ = 1.7 mag a decade)
        XCTAssertEqual(Accretion.absoluteMagnitude(supply: 0, mSun: 1e8, a: 0.9), .infinity)
    }
}
