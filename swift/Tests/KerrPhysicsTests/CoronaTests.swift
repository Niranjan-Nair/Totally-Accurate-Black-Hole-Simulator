import XCTest
@testable import KerrPhysics

final class CoronaTests: XCTestCase {
    /// ZJM96's index is the Kompaneets-with-escape index in terms of the Compton y of the same escape time:
    /// Γ − 1 = −3/2 + (9/4 + 4/y)^½ (Rybicki & Lightman 1979, eq. 7.76), y = 4θτ(1 + τ/3)
    func testIndexIsComptonY() {
        for (tau, theta) in [(0.3, 0.2), (1.0, 0.1), (3.0, 0.05), (10.0, 0.02)] {
            let y = Corona.comptonY(tau: tau, theta: theta)
            XCTAssertEqual(Corona.photonIndex(tau: tau, theta: theta) - 1, -1.5 + (2.25 + 4 / y).squareRoot(), accuracy: 1e-12)
        }

        // y = 1 ... the index of the textbook's "y ≈ 1": α = (−3 + √25)/2 = 1, Γ = 2
        XCTAssertEqual(-1.5 + (2.25 + 4.0).squareRoot(), 1, accuracy: 1e-12)
    }

    /// τ ≫ 1: Sunyaev & Titarchuk (1980, sphere), α = −3/2 + (9/4 + γ)^½, γ = π²/(3θ(τ + 2/3)²). ZJM96's interpolation has
    /// γ = 1/(θτ(1 + τ/3)) → 3/(θτ²): the same law, γ_ZJM/γ_ST → 9/π² as τ → ∞
    func testThickLimitIsSunyaevTitarchuk() {
        for (tau, theta) in [(1e3, 1e-5), (1e4, 1e-7)] {
            let al = Corona.photonIndex(tau: tau, theta: theta) - 1, gZ = (al + 1.5) * (al + 1.5) - 2.25
            let gST = .pi * .pi / (3 * theta * (tau + 2.0 / 3) * (tau + 2.0 / 3))

            XCTAssertEqual(gZ / gST, 9 / (.pi * .pi), accuracy: 0.003 * 1e3 / tau + 1e-4, "τ \(tau)")
        }
    }

    /// The solver's spectrum, far above the seed and below kT_e, is the analytic power law; at τ ≪ 1 it steepens as the analytic
    /// index does (fewer scatterings), at large τ it hardens
    func testSolverPowerLawMatchesAnalyticIndex() {
        let g = Corona.Kompaneets()
        let xs = 1e-6
        let q = g.x.map { abs(log($0 / xs)) < 0.5 * g.du ? 1.0 : 0 }   // a line at 10⁻⁶ kT_e

        for (tau, theta) in [(0.3, 0.2), (1.0, 0.2), (2.0, 0.1), (0.5, 0.4)] {
            let e = g.escape(q, theta: theta, tau: tau)
            func at(_ x: Double) -> Double { e[Int((log(x / g.x[0]) / g.du).rounded())] }

            let x1 = 1e-4, x2 = 1e-2   // photons per ln x ∝ x^{1−Γ}
            let gam = 1 - log(at(x2) / at(x1)) / log(x2 / x1)

            XCTAssertEqual(gam, Corona.photonIndex(tau: tau, theta: theta), accuracy: 0.03, "τ \(tau) θ \(theta)")
        }
    }

    /// Kompaneets scattering moves photons in energy but makes and destroys none; held long enough (τ ≫ 1) they settle to Wien's
    /// spectrum, mean energy 3kT_e
    func testPhotonConservationAndWienLimit() {
        let g = Corona.Kompaneets()
        let q = g.x.map { 1e30 * pow($0 / 1e-4, 2) * exp(-$0 / 1e-4) }   // a soft seed

        for tau in [0.1, 1.0, 5.0] {
            let e = g.escape(q, theta: 0.2, tau: tau)
            XCTAssertEqual(e.reduce(0, +) / q.reduce(0, +), 1, accuracy: 1e-9)
        }

        let e = g.escape(q, theta: 0.2, tau: 150)
        let mean = zip(e, g.x).reduce(0) { $0 + $1.0 * $1.1 } / e.reduce(0, +)

        XCTAssertEqual(mean, 3, accuracy: 0.05)

        // more scattering, more gain
        XCTAssertLessThan(g.amplification(q, theta: 0.2, tau: 0.5), g.amplification(q, theta: 0.2, tau: 1))
    }

    /// Energy balance (Haardt & Maraschi 1991): the corona gives out L_seed + f L = A L_seed, and the spectrum carries it; what leaves
    /// the system, the outer disc plus the outward half of the corona and its reflection, is the disc's whole light
    func testEnergyConservation() throws {
        let (m, a) = (1e8, 0.6), sup = Accretion.supply(forEddington: 0.1, mSun: m, a: a)
        let s = try XCTUnwrap(Corona.sed(supply: sup, mSun: m, a: a))

        XCTAssertEqual(s.lOut, s.amplification * s.lSeed, accuracy: 1e-9 * s.lOut)
        XCTAssertEqual(s.lOut - s.lSeed, s.fraction * s.lDisc, accuracy: 1e-6 * s.lOut)

        // the amplification the solver gives at the τ found is the energy balance's
        XCTAssertEqual(s.amplification, 1 + s.fraction * s.lDisc / s.lSeed, accuracy: 1e-9)

        // ∫ L_ν dν over everything that leaves = L_disc − (what the reflection carries, which isn't in the drawn spectrum)
        var total = 0.0
        let lo = log(1e11), hi = log(1e21), n = 3000, dl = (hi - lo) / Double(n)

        for i in 0..<n {
            let nu = exp(lo + (Double(i) + 0.5) * dl)
            total += s.lnu(nu) * nu * dl
        }

        XCTAssertEqual((total + s.lReflected) / s.lDisc, 1, accuracy: 0.01)
    }

    /// The seed disc spectrum (DiscSpectrum's rings) integrates to the disc luminosity the corona model's energy balance uses, and
    /// the solved corona's 2–10 keV index is the analytic one for the τ, θ found
    func testSeedIntegratesToDiscLuminosity() throws {
        let (m, a) = (1e9, 0.6), sup = Accretion.supply(forEddington: 0.1, mSun: m, a: a)
        let s = try XCTUnwrap(Corona.sed(supply: sup, mSun: m, a: a))

        // the disc spectrum alone (DiscSpectrum) integrates to the same ring sum the corona model uses
        var total = 0.0
        let lo = log(1e11), hi = log(1e18), n = 1400, dl = (hi - lo) / Double(n)
        let rOut = min(Accretion.selfGravityRadius(supply: sup, mSun: m, a: a), 1e6)

        for i in 0..<n {
            let nu = exp(lo + (Double(i) + 0.5) * dl)
            total += Accretion.discLnu(nu, supply: sup, mSun: m, a: a, rOut: rOut) * nu * dl
        }

        XCTAssertEqual(total / s.lDisc, 1, accuracy: 0.01)
        XCTAssertGreaterThan(s.tau, 0)
        XCTAssertGreaterThan(s.amplification, 1)

        // the measured index is the analytic one for the τ, θ found
        XCTAssertEqual(s.gamma, s.gammaAnalytic, accuracy: 0.03)
    }

    /// No thin disc under the corona (a hot flow inside): no disc–corona spectrum
    func testHotFlowHasNone() {
        XCTAssertNil(Corona.sed(supply: 1e-3, mSun: 1e8, a: 0.6))
    }

    /// The compact corona: energy is conserved (L_out = L_seed + f L, both faces) and a smaller sphere, seeing fewer of the disc's
    /// photons, is more photon-starved: larger amplification, harder spectrum (Haardt & Maraschi 1993; Stern et al. 1995)
    func testCompactCoronaConservesAndStarves() {
        let sup = 0.5, m = 1e8, a = 0.6

        guard let big = Corona.sed(supply: sup, mSun: m, a: a, lamp: (h: 10, rs: 8)), let small = Corona.sed(supply: sup, mSun: m, a: a, lamp: (h: 10, rs: 2))
        else { return XCTFail("no thin disc") }
        for q in [big, small] { XCTAssertEqual(q.lOut, q.lSeed + q.fraction * q.lDisc, accuracy: 1e-9 * q.lOut) }

        XCTAssertGreaterThan(small.amplification, big.amplification)
        XCTAssertLessThan(small.gamma, big.gamma)
    }

    /// The ×2 bracket finds the same self-gravitating radius as the ×1.05 walk, within their 0.1% and 5% resolutions
    func testSelfGravityBracketMatchesWalk() {
        for m in [1e6, 1e7, 1e8, 1e9, 1e10] { for sup in [0.001, 0.05, 0.5, 5, 50] { for a in [-0.9, 0.0, 0.6, 0.998] {
            let f = Accretion.selfGravityRadius(supply: sup, mSun: m, a: a), w = Accretion.selfGravityRadiusWalk(supply: sup, mSun: m, a: a)

            if w.isInfinite {
                XCTAssertTrue(f.isInfinite, "m \(m) sup \(sup) a \(a)")
                continue
            }

            XCTAssertEqual(f, w, accuracy: 0.003 * w, "m \(m) sup \(sup) a \(a)")
        } } }
    }
}
