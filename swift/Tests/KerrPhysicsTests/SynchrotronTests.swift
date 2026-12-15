// Ported from the tests in ../src/synchrotron.rs (all at q = 0), plus Kerr–Newman checks.
import XCTest
import KerrPhysics

private typealias SY = Synchrotron

/// K_ν(t) = ∫₀^∞ e^(−t cosh u) cosh(νu) du.
private func synBesselK(_ nu: Double, _ t: Double) -> Double {
    var s = 0.0
    let du = 0.002
    var u = 0.5 * du

    while u < 30.0 {
        let v = exp(-t * cosh(u)) * cosh(nu * u)

        if v < 1e-300 && u > 1.0 {
            break
        }

        s += v * du
        u += du
    }

    return s
}

/// Synchrotron function F(x) = x ∫_x^∞ K_5/3(t) dt, tabulated on a log grid
/// (cumulative trapezoid in ln t) and interpolated in ln x.
private struct SynchF {
    var lx: [Double]
    var f: [Double]

    init() {
        let n = 1600
        let (l0, l1) = (log(1e-6), log(80.0))

        lx = (0..<n).map { l0 + (l1 - l0) * Double($0) / Double(n - 1) }

        let kt = lx.map { synBesselK(5.0 / 3.0, exp($0)) * exp($0) }
        var tail = [Double](repeating: 0, count: n)

        for i in stride(from: n - 2, through: 0, by: -1) {
            tail[i] = tail[i + 1] + 0.5 * (kt[i] + kt[i + 1]) * (lx[i + 1] - lx[i])
        }

        f = zip(lx, tail).map { exp($0.0) * $0.1 }
    }

    func at(_ x: Double) -> Double {
        let l = log(x)
        let (l0, dl) = (lx[0], lx[1] - lx[0])
        let u = min(max((l - l0) / dl, 0.0), Double(lx.count - 2))
        let i = Int(u.rounded(.down))
        let w = u - Double(i)

        return f[i] * (1.0 - w) + f[i + 1] * w
    }
}

/// Exact angle-averaged thermal synchrotron emissivity of ultrarelativistic
/// Maxwell–Jüttner electrons, n(γ) = n γ² e^(−γ/Θ) / (Θ K₂(1/Θ)), pitch angles
/// isotropic: j_ν = (1/4π) ∫dγ n(γ) ½∫ sin α dα P_ν(γ, α),
/// P_ν = √3 e³ B sin α / (m_e c²) F(ν / ν_crit), ν_crit = (3/2) γ² ν_c sin α.
private func synJExact(_ sf: SynchF, _ n: Double, _ b: Double, _ theta: Double, _ nu: Double) -> Double {
    let nuc = SY.e * b / (2.0 * Double.pi * SY.me * SY.c)
    let norm = n / (theta * SY.k2(1.0 / theta))
    let (ng, na) = (400, 60)
    let gmax = 40.0 * theta
    var total = 0.0

    for i in 0..<ng {
        let g = (Double(i) + 0.5) / Double(ng) * gmax

        if g < 1.0 {
            continue
        }

        let ngam = norm * g * g * exp(-g / theta)
        var ang = 0.0

        for k in 0..<na {
            let al = (Double(k) + 0.5) / Double(na) * Double.pi
            let sa = sin(al)
            let x = nu / (1.5 * g * g * nuc * sa)

            if x > 50.0 {
                continue
            }

            ang += 0.5 * sa * (Double.pi / Double(na)) * 3.0.squareRoot() * pow(SY.e, 3) * b * sa / (SY.me * SY.c * SY.c) * sf.at(x)
        }

        total += ngam * ang * (gmax / Double(ng))
    }

    return total / (4.0 * Double.pi)
}

final class SynchrotronTests: XCTestCase {
    private static let sf = SynchF()

    func testSynchrotronFunctionKnownValues() {
        // F(x): peak 0.918 at x = 0.29; F(1) = 0.655; F(0.01) = 0.445 (Rybicki & Lightman);
        // F(10) from the asymptotic series √(πx/2) e^-x (1 + 55/72x − 10151/10368x²).
        let sf = Self.sf
        let f10 = (Double.pi * 5.0).squareRoot() * exp(-10.0) * (1.0 + 55.0 / 720.0 - 10151.0 / 1036800.0)

        for (x, want) in [(0.29, 0.918), (1.0, 0.655), (0.01, 0.445), (10.0, f10)] {
            XCTAssertLessThan(abs(sf.at(x) / want - 1.0), 0.01, "F(\(x)) = \(sf.at(x)) want \(want)")
        }
    }

    func testBesselK2FitIsAccurate() {
        for x in [0.05, 0.2, 0.5, 0.8, 1.0, 1.99, 2.01, 5.0, 10.0, 30.0] {
            let (fit, exact) = (SY.k2(x), synBesselK(2.0, x))
            XCTAssertLessThan(abs(fit / exact - 1.0), 1e-4, "K2(\(x)): \(fit) vs \(exact)")
        }
    }

    /// The MNY96 fit against the exact pitch-angle-averaged integral, over the range
    /// of x = 2ν/(3ν_cΘ²) that dominates images (the ring is bright near x ~ 1–100).
    func testThermalSynchrotronFitMatchesExactIntegral() {
        let sf = Self.sf
        let (n, b) = (1e6, 30.0)
        let nuc = SY.e * b / (2.0 * Double.pi * SY.me * SY.c)

        for theta in [5.0, 20.0] {
            for x in [1.0, 10.0, 100.0, 1000.0] {
                let nu = 1.5 * x * nuc * theta * theta
                let (fit, ex) = (SY.jNu(n: n, b: b, theta: theta, nu: nu), synJExact(sf, n, b, theta, nu))

                XCTAssertLessThan(abs(fit / ex - 1.0), 0.03, "Θ \(theta) x \(x): \(fit) vs \(ex)")
            }
        }
    }

    func testKirchhoffGivesBlackbodyWhenThick() {
        // A slab of optical depth ≫ 1 radiates B_ν(T_e): S = j/α.
        let (n, b, th, nu) = (1e7, 50.0, 10.0, 2.3e11)
        let s = SY.jNu(n: n, b: b, theta: th, nu: nu) / SY.alphaNu(n: n, b: b, theta: th, nu: nu)
        let bb = SY.planck(nu: nu, t: th * SY.me * SY.c * SY.c / SY.kb)

        XCTAssertLessThan(abs(s / bb - 1.0), 1e-12)

        // Rayleigh–Jeans at radio frequencies: hν ≪ kT_e.
        let rj = 2.0 * nu * nu * SY.kb * th * SY.me * SY.c * SY.c / SY.kb / (SY.c * SY.c)
        XCTAssertLessThan(abs(bb / rj - 1.0), 1e-3)
    }

    func testElectronTemperatureFollowsRBeta() {
        XCTAssertLessThan(abs(SY.rBeta(1e3, rHigh: 40.0, rLow: 1.0) - 40.0), 1e-3)
        XCTAssertLessThan(abs(SY.rBeta(1e-3, rHigh: 40.0, rLow: 1.0) - 1.0), 1e-3)

        var f = SY.Flow(n0: 1e6, h: 0.5, beta0: 3.0, rHigh: 40.0, rLow: 1.0, rh: 1.3)

        // Electrons are hotter in the low-β corona than in the midplane.
        let (mid, up) = (f.plasma(r: 10.0, z: 0.0), f.plasma(r: 10.0, z: 8.0))

        XCTAssertGreaterThan(up.thetaE, 1.5 * mid.thetaE, "\(mid) \(up)")

        // Sgr A*-like numbers near the hole: B of tens of gauss, T_e ~ 10^11 K.
        f = SY.Flow(n0: 3e7, h: 0.5, beta0: 10.0, rHigh: 10.0, rLow: 1.0, rh: 1.3)

        let p = f.plasma(r: 5.0, z: 0.0)
        let te = p.thetaE * SY.me * SY.c * SY.c / SY.kb

        XCTAssertTrue(p.b > 5.0 && p.b < 200.0 && te > 1e10 && te < 1e12, "\(p), T_e = \(te)")

        // The funnel is empty.
        XCTAssertLessThan(f.plasma(r: 20.0, z: 19.9).n, 1e-6 * f.plasma(r: 20.0, z: 0.0).n)
    }

    /// The R_high scan of the EHT papers: with cool disk electrons (large R_high)
    /// the 230 GHz emission moves off the midplane towards the funnel wall; with
    /// R_high ≈ 1 it comes from the disk body.
    func testHighRHighMovesEmissionOffTheMidplane() {
        func height(_ rHigh: Double) -> Double {
            let f = SY.Flow(n0: 1e6, h: 0.5, beta0: 10.0, rHigh: rHigh, rLow: 1.0, rh: 1.35)
            let r = 6.0
            var (w, wz) = (0.0, 0.0)

            for i in 0..<200 {
                let z = (Double(i) + 0.5) / 200.0 * 5.5
                let p = f.plasma(r: r, z: z)
                let j = p.n > 0.0 ? SY.jNu(n: p.n, b: p.b, theta: p.thetaE, nu: 2.3e11) : 0.0

                w += j
                wz += j * z
            }

            return wz / w / r // emission-weighted |z|/r
        }

        let (lo, hi) = (height(1.0), height(160.0))
        XCTAssertGreaterThan(hi, 1.5 * lo, "R_high 1 → \(lo), R_high 160 → \(hi)")
    }

    func testJetPowerNeedsSpin() {
        XCTAssertEqual(SY.bzPower(a: 0.0), 0.0)
        XCTAssertLessThan(abs(SY.bzPower(a: 1.0) - 1.0), 1e-12)
        XCTAssertLessThan(SY.bzPower(a: 0.5), SY.bzPower(a: 0.9))
    }

    // MARK: - Charge

    /// Ω_H = a/(r₊² + a²) with r₊ = 1 + √(1 − a² − q²): no jet without spin, whatever
    /// the charge; at fixed spin, charge raises Ω_H (smaller horizon); at extremality
    /// a² + q² = 1, r₊ = 1 and Ω_H = a/(1 + a²).
    func testJetPowerWithCharge() {
        XCTAssertEqual(SY.bzPower(a: 0.0, q: 0.8), 0.0)
        XCTAssertGreaterThan(SY.bzPower(a: 0.5, q: 0.6), SY.bzPower(a: 0.5))

        let a = 0.6, q = 0.8
        let om = a / (1.0 + a * a)

        XCTAssertLessThan(abs(SY.bzPower(a: a, q: q) - (om / 0.5) * (om / 0.5)), 1e-12)
        XCTAssertLessThan(abs(SY.bzPower(a: 0.3, q: 0) - SY.bzPower(a: -0.3, q: 0)), 1e-15)
    }

    /// The flow's funnel sits on the Kerr–Newman horizon.
    func testFlowAnchorsOnTheChargedHorizon() {
        let f = SY.Flow(n0: 1e6, h: 0.5, beta0: 10.0, rHigh: 40.0, rLow: 1.0, a: 0.0, q: 0.8)
        XCTAssertLessThan(abs(f.rh - 1.6), 1e-12) // 1 + √(1 − 0.64)
        let g = SY.Flow(n0: 1e6, h: 0.5, beta0: 10.0, rHigh: 40.0, rLow: 1.0, a: 0.5, q: 0.5)
        XCTAssertLessThan(abs(g.rh - (1.0 + 0.5.squareRoot())), 1e-12)
    }
}
