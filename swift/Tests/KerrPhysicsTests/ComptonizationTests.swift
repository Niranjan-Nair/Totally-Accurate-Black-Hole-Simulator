// The synchrotron self-Compton spectrum (Comptonization.swift), against analytic results.
import XCTest
import KerrPhysics

private typealias CO = Comptonization

final class ComptonizationTests: XCTestCase {
    /// Klein–Nishina: σ_T and its first corrections for soft photons (Rybicki & Lightman 7.6a), (3/8) σ_T (ln 2x + ½)/x for hard ones (7.6b)
    func testKleinNishinaLimits() {
        XCTAssertEqual(CO.kleinNishina(1e-6), 1 - 2e-6, accuracy: 1e-11)

        for x in [2e-3, 1e-2] {   // (the full formula, past the series' switch)
            XCTAssertEqual(CO.kleinNishina(x), 1 - 2 * x + 5.2 * x * x - 13.3 * x * x * x, accuracy: 40 * pow(x, 4))
        }

        let x = 1e4
        XCTAssertEqual(CO.kleinNishina(x) / (0.375 * (log(2 * x) + 0.5) / x), 1, accuracy: 2e-3)
    }

    /// The thermally averaged cross-section: σ_T for soft photons however hot the electrons; Klein–Nishina's for cold electrons;
    /// the table as the quadrature
    func testHotCross() {
        XCTAssertEqual(CO.hotCrossExact(eps: 1e-9, theta: 30), 1, accuracy: 1e-4)
        XCTAssertEqual(CO.hotCrossExact(eps: 0.5, theta: 0.003) / CO.kleinNishina(0.5), 1, accuracy: 0.01)

        for (e, t) in [(3e-4, 7.0), (0.03, 0.4), (2.0, 0.05), (1e-6, 200.0)] {
            XCTAssertEqual(CO.hotCross(eps: e, theta: t) / CO.hotCrossExact(eps: e, theta: t), 1, accuracy: 0.01, "ε \(e) Θ \(t)")
        }

        XCTAssertLessThan(CO.hotCross(eps: 1e-2, theta: 10), 0.8 * CO.kleinNishina(1e-2))   // (εγ ~ 0.3: well into Klein–Nishina)
    }

    /// The Maxwell–Jüttner sampler: ⟨γ⟩ = K₁/K₂ + 3Θ, either side of its switch between methods
    func testMaxwellJuttnerMean() {
        var g = CO.RNG(seed: 7)

        for th in [0.05, 0.3, 0.5, 0.6, 3.0, 50.0] {
            let n = 100_000
            var s = 0.0, s2 = 0.0

            for _ in 0..<n {
                let x = CO.sampleGamma(theta: th, &g)

                s += x
                s2 += x * x
            }

            let mean = s / Double(n), err = ((s2 / Double(n) - mean * mean) / Double(n)).squareRoot()
            XCTAssertEqual(mean, CO.meanGamma(theta: th), accuracy: 4 * err + 1e-9, "Θ \(th)")
        }
    }

    /// Mean energy gain per scattering of soft photons: 4Θ K₃/K₂ exactly (→ 4Θ + 16Θ² at both ends, Rybicki & Lightman 7.21),
    /// and the recoil −ε off cold electrons
    func testMeanEnergyGainPerScattering() {
        XCTAssertEqual(CO.meanGain(theta: 0.01) / (4 * 0.01 + 16 * 1e-4), 1, accuracy: 0.02)
        XCTAssertEqual(CO.meanGain(theta: 100) / (4 * 100 + 16 * 1e4), 1, accuracy: 0.01)

        var g = CO.RNG(seed: 11)
        let k = SIMD3<Double>(0, 0, 1)

        for th in [0.05, 0.5, 2.0, 10.0] {
            let n = 100_000, eps = 1e-10
            var s = 0.0, s2 = 0.0

            for _ in 0..<n {
                let r = CO.scatter(eps: eps, k: k, theta: th, &g).eps / eps - 1

                s += r
                s2 += r * r
            }

            let mean = s / Double(n), err = ((s2 / Double(n) - mean * mean) / Double(n)).squareRoot()

            XCTAssertEqual(mean, CO.meanGain(theta: th), accuracy: 4 * err, "Θ \(th)")
            XCTAssertEqual(mean / (4 * th + 16 * th * th), 1, accuracy: 0.25)   // (the approximation itself, within its error)
        }

        // cold electrons: ⟨Δε/ε⟩ = 4Θ − ε to first order (Rybicki & Lightman 7.36)
        let eps = 0.01, th = 1e-3, n = 100_000
        var s = 0.0
        for _ in 0..<n { s += CO.scatter(eps: eps, k: k, theta: th, &g).eps / eps - 1 }

        XCTAssertEqual(s / Double(n), 4 * th - eps, accuracy: 0.1 * eps)
    }

    /// Bremsstrahlung: Narayan & Yi 1995's fits meet at Θ = 1; non-relativistic electron–ion emission is Rybicki & Lightman's
    /// 1.4×10⁻²⁷ √T n² ḡ (5.15b) with a Gaunt factor between 1.1 and 1.5; the spectrum integrates to the cooling rate
    func testBremsstrahlung() {
        let n = 1e6
        XCTAssertEqual(CO.bremsCooling(n: n, theta: 1 - 1e-9) / CO.bremsCooling(n: n, theta: 1 + 1e-9), 1, accuracy: 2e-3)

        let th = 1e-4, t = th * CO.mec2 / 1.380_649e-16
        let gaunt = CO.bremsCooling(n: n, theta: th) / (1.4e-27 * t.squareRoot() * n * n)   // (e–e is negligible this cold)

        XCTAssertGreaterThan(gaunt, 1.1)
        XCTAssertLessThan(gaunt, 1.5)

        let th2 = 3.0, kt = th2 * CO.mec2 / 6.626_070_15e-27
        var s = 0.0, x = 1e-6 * kt

        while x < 60 * kt {
            let dx = 1e-3 * x

            s += CO.bremsEmissivity(n: n, theta: th2, nu: x * 1.0005) * dx
            x += dx
        }

        XCTAssertEqual(s / CO.bremsCooling(n: n, theta: th2), 1, accuracy: 2e-3)
    }

    /// The shader's absorption is Kirchhoff's law on Mahadevan et al.'s emissivity (Synchrotron.alphaNu) in the Rayleigh–Jeans limit
    func testSynchrotronAbsorptionAsTheShader() {
        for nu in [1e9, 2.3e11, 1e13] {
            XCTAssertEqual(CO.synchAlpha(n: 1e6, b: 20, theta: 10, nu: nu) / Synchrotron.alphaNu(n: 1e6, b: 20, theta: 10, nu: nu), 1, accuracy: 1e-3)
        }

        XCTAssertEqual(CO.synchAlpha(n: 1e6, b: 20, theta: 0.07, nu: 1e9), 0)   // (the shader's cut)
    }

    /// The flow is the shader's, as Synchrotron.Flow (its CPU reference) has it, outside the ISCO, without the jet sheath
    func testHotFlowIsTheShaders() {
        let f = CO.HotFlow(ne0: 1e6, rHigh: 40, a: 0.5, jet: 0, mSun: 4e6)
        let ref = Synchrotron.Flow(n0: 1e6, h: 0.5, beta0: 10, rHigh: 40, rLow: 1, a: 0.5)

        for (r, z) in [(6.0, 0.0), (10.0, 3.0), (30.0, -12.0), (50.0, 30.0)] {
            let c = f.cell(SIMD3(sqrt(r * r - z * z), 0, z)), p = ref.plasma(r: r, z: z)

            XCTAssertEqual(c.n0 / p.n, 1, accuracy: 1e-9)
            XCTAssertEqual(c.th0 / p.thetaE, 1, accuracy: 1e-9)
            XCTAssertEqual(c.b0 / p.b, 1, accuracy: 1e-9)
        }

        XCTAssertEqual(f.cell(SIMD3(70, 0, 0)).n0, 0)   // (nothing beyond HOTRMAX)
    }

    /// A soft source at the centre of a uniform sphere of Thomson depth τ ≪ 1: e^−τ escapes unscattered; the first order carries
    /// (1 − e^−τ) A of the energy (A = 1 + 4Θ K₃/K₂, the light from the centre meeting the electrons from all sides). Each further
    /// order has a share p of the photons, the chance of scattering again from where they last did (found here by a separate
    /// geometric calculation), at about A times the energy, so F_ν ∝ ν^−α, α = −ln p / ln A (Rybicki & Lightman §7.7;
    /// Dermer, Liang & Canfield 1991): the order-by-order argument that gives the power law of unsaturated Comptonization.
    func testSphereScatteringOrdersAndPowerLaw() {
        let tau = 0.01, th = 0.02, R = 1e12, n = tau / (CO.sigmaT * R), eps0 = 1e-8
        var m = CO.Medium(rIn: 0, rOut: 1, lengthCm: R) { x in (x * x).sum() <= 1 ? CO.Cell(n: n, theta: th, b: 0) : CO.Cell() }

        m.synchrotron = false
        m.bremsstrahlung = false
        m.stepFrac = 0.05
        m.minStep = 0.01

        let sp = CO.pointSource(m, x0: .zero, eps: eps0, photons: 1e40, chains: 20_000, seed: 3)
        let w = pow(10, 0.05) - pow(10, -0.05)
        func energy(_ a: [Double]) -> Double { zip(a, sp.nu).reduce(0) { $0 + $1.0 * $1.1 * w } }
        XCTAssertEqual(energy(sp.synch) / sp.emitted, exp(-tau), accuracy: 1e-4)

        let A = 1 + CO.meanGain(theta: th)
        XCTAssertEqual(energy(sp.orders[0]) / sp.emitted / ((1 - exp(-tau)) * A), 1, accuracy: 0.03)

        // the chance of a third scattering: from second-scattering points (on chords from first-scattering points, which lie
        // evenly along radii, each chord weighted by its chance of a scattering), along a direction turned by Thomson's
        // (1 + cos²θ) from the last (the electrons are cool enough here, Θ = 0.02, for that and for A to be the isotropic average)
        var g = CO.RNG(seed: 5), num = 0.0, den = 0.0

        func thomson(_ k: SIMD3<Double>) -> SIMD3<Double> {
            var mu = 0.0

            repeat { mu = 2 * g.next() - 1 } while 2 * g.next() > 1 + mu * mu
            let a = abs(k.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
            var e1 = a - (a * k).sum() * k

            e1 /= (e1 * e1).sum().squareRoot()
            let e2 = SIMD3<Double>(k.y * e1.z - k.z * e1.y, k.z * e1.x - k.x * e1.z, k.x * e1.y - k.y * e1.x), ph = 2 * Double.pi * g.next()

            return mu * k + (1 - mu * mu).squareRoot() * (cos(ph) * e1 + sin(ph) * e2)
        }

        func chord(_ x: SIMD3<Double>, _ d: SIMD3<Double>) -> Double {
            let b = (x * d).sum()
            return -b + (b * b - (x * x).sum() + 1).squareRoot()
        }

        for _ in 0..<400_000 {
            let x1 = SIMD3<Double>(0, 0, g.next()), d1 = thomson(SIMD3(0, 0, 1)), l1 = chord(x1, d1), x2 = x1 + g.next() * l1 * d1
            let w1 = -expm1(-tau * l1)

            num += w1 * -expm1(-tau * chord(x2, thomson(d1)))
            den += w1
        }

        let p = num / den

        // order by order: photon shares and mean energies
        let n2 = sp.orderPhotons[1], n3 = sp.orderPhotons[2]
        let e2 = sp.orderEnergy[1] / n2, e3 = sp.orderEnergy[2] / n3

        XCTAssertEqual(n3 / n2 / p, 1, accuracy: 0.03)

        // The energy per order is A only on average over all scatterings: those photons that scatter again were mostly turned
        // back into the sphere, through large angles, which take more from the electrons (the gain goes as 1 − cos θ). The
        // order-by-order argument ignores that, so it holds here to ~20% in the gain (and so in α); it is exact for the photons'
        // shares above, and for the mean gain per scattering (testMeanEnergyGainPerScattering).
        XCTAssertEqual((e3 / e2 - 1) / (A - 1), 1.1, accuracy: 0.15)

        let alpha = CO.powerLawIndex(tau: p, theta: th)
        XCTAssertEqual(-log(n3 / n2) / log(e3 / e2), alpha, accuracy: 0.2 * alpha)
    }

    /// The unscattered light (the formal solution): a uniform sphere shines as a blackbody's surface, 4π²R² B_ν (Rayleigh–Jeans), where
    /// it is optically thick, and as its volume, (4/3)πR³ 4π j_ν, where it is thin
    func testSphereThickAndThin() {
        let th = 10.0, b = 30.0, ne = 1e5, R = 1e15
        var m = CO.Medium(rIn: 0, rOut: 1, lengthCm: R) { x in (x * x).sum() <= 1 ? CO.Cell(n: ne, theta: th, b: b) : CO.Cell() }

        m.bremsstrahlung = false
        m.minStep = 0.01

        var o = CO.Options()
        (o.nR, o.nTh, o.nDir, o.packets, o.nMu, o.nB, o.nPsi) = (1, 1, 1, 1, 4, 32, 8)

        let sp = CO.spectrum(m, o)
        let kb = 1.380_649e-16, c = 2.997_924_58e10, T = th * CO.mec2 / kb
        var thick = 0, thin = 0

        for (i, f) in sp.nu.enumerated() {
            let tau = CO.synchAlpha(n: ne, b: b, theta: th, nu: f) * R

            if tau > 300 {
                XCTAssertEqual(sp.synch[i] / (4 * .pi * .pi * R * R * 2 * f * f * kb * T / (c * c)), 1, accuracy: 0.03, "ν \(f)")
                thick += 1
            } else if tau < 1e-3 && tau > 0 {
                let j = CO.synchAlpha(n: ne, b: b, theta: th, nu: f) * 2 * f * f * kb * T / (c * c)

                XCTAssertEqual(sp.synch[i] / (4.0 / 3 * .pi * pow(R, 3) * 4 * .pi * j), 1, accuracy: 0.03, "ν \(f)")
                thin += 1
            }
        }

        XCTAssertGreaterThan(thick, 0)
        XCTAssertGreaterThan(thin, 0)
    }
}
