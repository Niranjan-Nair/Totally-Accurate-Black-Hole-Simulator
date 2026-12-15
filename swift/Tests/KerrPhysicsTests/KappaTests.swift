// κ-distribution electrons (Comptonization.Kappa): Pandya et al. 2016's fits against their analytic limits, the published κ and w
// prescriptions, the sampler, and the transfer through a uniform κ sphere.
import XCTest
import KerrPhysics

private typealias CO = Comptonization
private typealias KA = Comptonization.Kappa

final class KappaTests: XCTestCase {
    /// Ball, Sironi & Özel 2018 eq. 5 (κ = p + 1): p → 1.8 + 0.7/√σ at low β (their footnote), and σ = 1, β → 0 gives p = 2.5;
    /// Davelaar et al. 2019's width: the κ electrons' energy 3κ/(κ − 3) w (their eq. 3) = 3Θ_e + ε̃ B²/(8π n m_e c²)
    func testPrescriptions() {
        XCTAssertEqual(KA.ball(sigma: 1, beta: 0), 3.5, accuracy: 1e-12)
        XCTAssertEqual(KA.ball(sigma: 4, beta: 1e-6) - 1, 1.8 + 0.35, accuracy: 1e-3)
        XCTAssertEqual(KA.ball(sigma: 1, beta: 10), 3.5 + 3.7, accuracy: 1e-9)   // (tanh → 1)

        let mpme = 1.672_621_923_69e-24 / 9.109_383_7015e-28

        for (k, th, sig, eps, r) in [(4.0, 10.0, 0.5, 0.0, 20.0), (5.5, 3.0, 2.0, 1.0, 20.0), (3.5, 30.0, 1.0, 0.015, 5.0)] {
            let w = KA.width(kappa: k, thetaE: th, sigma: sig, eps: eps, r: r, rInj: 10)
            let et = eps * 0.5 * (1 + tanh(r - 10))

            XCTAssertEqual(3 * k / (k - 3) * w, 3 * th + et * sig * mpme / 2, accuracy: 1e-6 * (3 * th + et * sig * mpme))
        }
    }

    /// The distribution's mean Lorentz factor → 3κw/(κ − 3) for κw ≫ 1 (the energy Davelaar et al. 2019 use), and the sampler draws it
    func testMeanEnergyAndSampler() {
        for (k, w) in [(3.5, 100.0), (5.0, 300.0), (7.0, 1000.0)] {
            XCTAssertEqual(KA.meanGamma(kappa: k, w: w) / (3 * k * w / (k - 3)), 1, accuracy: 3 / (k * w), "κ \(k)")
        }

        var g = CO.RNG(seed: 7)

        for (k, w) in [(6.0, 0.5), (6.0, 20.0), (7.5, 3.0)] {   // (κ > 5: finite variance)
            let n = 400_000
            var s = 0.0, s2 = 0.0

            for _ in 0..<n {
                let x = KA.sampleGamma(kappa: k, w: w, &g)

                s += x
                s2 += x * x
            }

            let m = s / Double(n), sd = ((s2 / Double(n) - m * m) / Double(n)).squareRoot()
            XCTAssertEqual(m, KA.meanGamma(kappa: k, w: w), accuracy: 5 * sd, "κ \(k), w \(w)")
        }

        // the tail: for κ = 3.5 the share above γ = 100 κw is ∫ dn/dγ ∝ γ^−(κ−1): (100)^−(κ−2) of it, to its core's correction
        let k = 3.5, w = 10.0
        var above = 0
        let n = 2_000_000
        for _ in 0..<n { if KA.sampleGamma(kappa: k, w: w, &g) > 1 + 100 * k * w { above += 1 } }

        let exact = { () -> Double in   // ∫ over t > 100κw / ∫ all, by quadrature in ln t
            var a = 0.0, b = 0.0
            let K = k * w

            for i in 0..<40_000 {
                let span: Double = log(1e16) - log(1e-8), u: Double = (Double(i) + 0.5) / 40_000
                let t: Double = exp(log(1e-8) + u * span)
                let root: Double = (t * (t + 2)).squareRoot(), tail: Double = exp(-(k + 1) * log1p(t / K))
                let f: Double = (1 + t) * root * tail * t

                b += f
                if t > 100 * K { a += f }
            }

            return a / b
        }()

        XCTAssertEqual(Double(above) / Double(n), exact, accuracy: 5 * (exact / Double(n)).squareRoot())
    }

    /// ₂F₁ in the absorptivity: the series and the connection formula agree where both converge
    func testHypergeometric() {
        for k in [3.2, 4.5, 7.5] { for K in [0.55, 0.8, 0.95] {   // (the alternating series loses digits to cancellation near κw = 1)
            let w = K / k
            XCTAssertEqual(KA.lowCore(k, w: w, transform: true) / KA.lowCore(k, w: w, transform: false), 1, accuracy: 1e-5, "κ \(k), κw \(K)")
        } }
    }

    /// κ → ∞: the low-frequency emissivity J_lo = X_κ^⅓ sinθ 4πΓ(κ − 4/3)/(3^{7/3}Γ(κ − 2)) becomes the thermal one at Θ_e = w
    /// (Pandya et al.'s thermal fit, (√2π/27) sinθ 2^{11/6} X^⅓, X = ν/ν_s, ν_s = (2/9)ν_c Θ² sinθ: also Leung et al. 2011's), exactly;
    /// and the low-frequency source function j_lo/α_lo tends to the Rayleigh–Jeans 2ν²k w/c² of that thermal plasma (to the fits' 2%:
    /// for w → ∞ the constants give 0.979; at w = 10 the ₂F₁'s second part, ∝ (κw)^−4/3 κ^4/3, adds ~4%).
    func testThermalLimit() {
        let s = 0.8

        for k in [1e3, 1e5] { for w in [10.0, 1000.0] {
            let kappaLo = s * KA.jLo(k) * pow(1 / (w * w * k * k * s), 1.0 / 3)   // J_lo per (ν/ν_c)^⅓
            let thermalLo = 2.0.squareRoot() * Double.pi / 27 * s * pow(2, 11.0 / 6) * pow(1 / (2.0 / 9 * w * w * s), 1.0 / 3)

            XCTAssertEqual(kappaLo / thermalLo, 1, accuracy: 2.0 / k)

            // j/α = ν m_e ν_c J/A, so S/(2ν² m_e w) = J_lo/(2 w A_lo ν/ν_c)
            let x = 1e-3, nuOverNuc = x * w * w * k * k * s
            let S = s * KA.jLo(k) * cbrt(x) / (KA.aLo(k, w: w) * pow(x, -2.0 / 3)) / nuOverNuc

            XCTAssertEqual(S / (2 * w), 1, accuracy: 0.025, "κ \(k), w \(w)")
            if w > 100 { XCTAssertEqual(S / (2 * w), 0.9788, accuracy: 0.002) }   // (4π·3·41/(20·3^{5/2}πΓ(5/3)Γ(4/3))/2)
        } }
    }

    /// High frequency: J_hi is exactly the power-law emissivity (Pandya et al.'s, = Rybicki & Lightman 6.36) of the tail dn/dγ =
    /// n (κ − 2)(κ − 1)κ^{κ−1}w^{κ−2}/2 · γ^−(κ−1) (their N for κw ≫ 1); the full fits' slopes are −(κ − 2)/2 (j) and −(κ + 3)/2 (α)
    func testPowerLawLimit() {
        for k in [3.5, 5.0, 7.0] {
            let w = 20.0, p = k - 1, s = 0.6
            let pl = pow(3, p / 2) * (p - 1) * s / (2 * (p + 1)) * tgamma((3 * p - 1) / 12) * tgamma((3 * p + 19) / 12)

            // tail coefficient / (p − 1) is the power law's n' (γ_min = 1); its J at ν/ν_c = X (wκ)² s
            let nPrime = (k - 1) * pow(k, k - 1) * pow(w, k - 2) / 2
            let x = 1e9, jPL = nPrime * pl * pow(x * w * w * k * k * s / s, -(p - 1) / 2)

            XCTAssertEqual(s * KA.jHi(k) * pow(x, -(k - 2) / 2) / jPL, 1, accuracy: 1e-9, "κ \(k)")
            XCTAssertEqual(KA.J(x: x, sinTheta: s, kappa: k) / jPL, 1, accuracy: 0.01)

            let dj = log(KA.J(x: 2 * x, sinTheta: s, kappa: k) / KA.J(x: x, sinTheta: s, kappa: k)) / log(2.0)
            XCTAssertEqual(dj, -(k - 2) / 2, accuracy: 0.01)

            let b = 30.0, n = 1e5, nu = 1e18
            let da = log(KA.absorptivity(n: n, b: b, kappa: k, w: w, nu: 2 * nu, sinTheta: s) / KA.absorptivity(n: n, b: b, kappa: k, w: w, nu: nu, sinTheta: s)) / log(2.0)

            XCTAssertEqual(da, -(k + 3) / 2, accuracy: 0.01)
        }
    }

    /// The angle-averaged tables against the quadrature they tabulate, between nodes and beyond their ends
    func testAngleAverageTables() {
        for k in [3.0137, 4.4, 6.789, 7.99] {
            for ly in stride(from: -11.3, through: 13.1, by: 0.737) {
                let y = pow(10, ly)

                XCTAssertEqual(KA.jAvg(y: y, kappa: k) / KA.jAvgExact(y: y, kappa: k), 1, accuracy: 3e-3, "J κ \(k) y \(y)")
                XCTAssertEqual(KA.gAvg(u: y, kappa: k) / KA.gAvgExact(u: y, kappa: k), 1, accuracy: 3e-3, "G κ \(k) u \(y)")
            }
        }

        // and the averaged coefficients are the sphere's averages of the fits at each angle
        let n = 1e6, b = 20.0, k = 4.2, w = 15.0
        let pre = KA.pre(n: n, b: b, kappa: k, w: w)!

        for nu in [1e9, 1e11, 1e13, 1e15] {
            var j = 0.0, a = 0.0
            let m = 4000

            for i in 0..<m {   // ½∫₀^π sinθ dθ, midpoints in μ = cos θ
                let mu = (Double(i) + 0.5) / Double(m), s = (1 - mu * mu).squareRoot()

                j += KA.emissivity(n: n, b: b, kappa: k, w: w, nu: nu, sinTheta: s) / Double(m)
                a += KA.absorptivity(n: n, b: b, kappa: k, w: w, nu: nu, sinTheta: s) / Double(m)
            }

            let q = KA.coefficients(pre, nu: nu)

            XCTAssertEqual(q.j4 / (4 * .pi * j), 1, accuracy: 3e-3, "ν \(nu)")
            XCTAssertEqual(q.a / a, 1, accuracy: 3e-3, "ν \(nu)")
        }
    }

    /// The formal solution with κ electrons: a uniform sphere shines as (4/3)πR³ 4π j̄_ν where thin and 4π²R² j̄_ν/ᾱ_ν where thick
    func testKappaSphereThickAndThin() {
        let th = 10.0, b = 30.0, ne = 1e5, R = 1e15, k = 4.0, w = 7.5
        var m = CO.Medium(rIn: 0, rOut: 1, lengthCm: R) { x in
            guard (x * x).sum() <= 1 else { return CO.Cell() }
            var c = CO.Cell(n: ne, theta: th, b: b)

            c.k0 = k
            c.w0 = w
            return c
        }

        m.bremsstrahlung = false
        m.minStep = 0.01

        var o = CO.Options()
        (o.nR, o.nTh, o.nDir, o.packets, o.nMu, o.nB, o.nPsi) = (1, 1, 1, 1, 4, 32, 8)

        let sp = CO.spectrum(m, o), pre = KA.pre(n: ne, b: b, kappa: k, w: w)!
        var thick = 0, thin = 0

        for (i, f) in sp.nu.enumerated() {
            let q = KA.coefficients(pre, nu: f), tau = q.a * R

            if tau > 300 {
                XCTAssertEqual(sp.synch[i] / (4 * .pi * .pi * R * R * q.j4 / (4 * .pi) / q.a), 1, accuracy: 0.03, "ν \(f)")
                thick += 1
            } else if tau < 1e-3 && tau > 0 {
                XCTAssertEqual(sp.synch[i] / (4.0 / 3 * .pi * pow(R, 3) * q.j4), 1, accuracy: 0.03, "ν \(f)")
                thin += 1
            }
        }

        XCTAssertGreaterThan(thick, 0)
        XCTAssertGreaterThan(thin, 0)
    }

    /// The hot flow: thermal unless asked; with κ, only where 3 < κ ≤ 8, the sheath alone when `jetOnly`
    func testHotFlowKappa() {
        var f = CO.HotFlow(ne0: 2.4e6, rHigh: 160, a: 0.94, jet: 1, mSun: 6.5e9)
        let pts: [SIMD3<Double>] = [SIMD3(4, 0, 0), SIMD3(10, 0, 0), SIMD3(4, 0, 6), SIMD3(5.5, 0, 10), SIMD3(3, 0, 3)]

        for x in pts {
            let c = f.cell(x)

            XCTAssertEqual(c.k0, 0)
            XCTAssertEqual(c.k1, 0)
        }

        f.kappa = CO.KappaModel(eps: 0)
        var any = 0

        for x in pts {
            let c = f.cell(x)

            for (k, w, th) in [(c.k0, c.w0, c.th0), (c.k1, c.w1, c.th1)] where k > 0 {
                any += 1
                XCTAssertTrue(k > 3 && k <= 8)
                XCTAssertEqual(w, (k - 3) / k * th, accuracy: 1e-12 * th)
            }
        }

        XCTAssertGreaterThan(any, 0)
        f.kappa = CO.KappaModel(eps: 0, jetOnly: true)
        for x in pts { XCTAssertEqual(f.cell(x).k0, 0) }
    }
}
