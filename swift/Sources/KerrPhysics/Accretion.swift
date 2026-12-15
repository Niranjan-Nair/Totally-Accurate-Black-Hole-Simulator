// How a black hole takes in the gas that reaches it: which kind of flow forms, where, and how much light it gives.
// Nothing here is told what kind of object it makes. It is given the hole and how much gas arrives, and the published
// physics of accretion decides the rest.
import Foundation

public enum Accretion {
    // cgs
    static let G = 6.674e-8, c = 2.998e10, mSun = 1.989e33, year = 3.156e7

    /// Electron-scattering opacity of ionised hydrogen, cm² g⁻¹ (the usual Eddington limit's)
    public static let kappaES = 0.4

    /// Viscosity parameter of hot, two-temperature flows (Narayan, Mahadevan & Quataert 1998 use 0.1–0.3; 0.3 here)
    public static let alphaHot = 0.3

    /// Eddington luminosity, erg s⁻¹: radiation pressure on electrons balances gravity on protons
    public static func eddingtonLuminosity(mSun m: Double) -> Double { 4 * .pi * G * m * mSun * c / kappaES }

    /// Ṁ_Edd ≡ L_Edd / (0.1 c²), M☉ yr⁻¹: the scale ṁ is measured in (Narayan & Yi 1995's convention)
    public static func eddingtonRate(mSun m: Double) -> Double { eddingtonLuminosity(mSun: m) / (0.1 * c * c) * year / mSun }

    /// The largest ṁ at which a hot, two-temperature flow can exist at r (M): above it the ions pass their heat to the electrons, which
    /// radiate it, faster than the gas falls in, and the flow collapses to a thin disc. ṁ_crit ≈ 0.3 α² inside about 10³ Schwarzschild
    /// radii, falling as r^−½ beyond (Narayan, Mahadevan & Quataert 1998; Abramowicz et al. 1995). With α = 0.3 a hot flow gives way
    /// at L ≈ 3% L_Edd, where black-hole binaries are seen to change state (1–4%: Maccarone 2003).
    public static func criticalRate(r: Double, alpha: Double = alphaHot) -> Double {
        let rs = r / 2, flat = 0.3 * alpha * alpha
        return rs <= 1e3 ? flat : flat * (rs / 1e3).squareRoot().reciprocal
    }

    public struct State: Equatable {
        public let mdot: Double          // Ṁ / Ṁ_Edd
        public let truncation: Double    // M: the thin disc's inner edge (the ISCO when there is no hot flow; ∞ when there is no thin disc)
        public let efficiency: Double    // L / Ṁc²
        public let luminosity: Double    // erg s⁻¹
        public let eddington: Double     // L / L_Edd
        public var thinDisc: Bool { truncation.isFinite }
        public var hotFlow: Bool { truncation > isco * 1.0001 }
        let isco: Double
    }

    /// The flow that forms when `supply` M☉ yr⁻¹ reaches a hole of `mSun`, spin `a`, charge `q`. Where a hot flow can exist it does
    /// (the strong-ADAF principle: Narayan & Yi 1995), so the thin disc starts where ṁ first exceeds ṁ_crit(r), at the ISCO if it does
    /// there. The thin disc radiates its binding energy at its inner edge, 1 − E(r_tr) (Novikov & Thorne 1973, with the inner edge's
    /// torque j), the hot flow inside it a share ṁ/ṁ_crit of what it is given (radiatively inefficient: Narayan & Yi 1995; Xie & Yuan 2012
    /// find about that, between 10⁻³ and 10⁻¹ ṁ_crit).
    public static func state(supply: Double, mSun m: Double, a: Double, q: Double = 0, j: Double = 0, rOut: Double = .infinity) -> State {
        let mdot = max(supply, 0) / eddingtonRate(mSun: m), rin = Kerr.isco(a: a, q: q)
        let crit = criticalRate(r: rin)
        var rtr: Double

        if mdot >= crit { rtr = rin }
        else {   // beyond 10³ R_S, ṁ_crit ∝ r^−½: the radius where it has fallen to ṁ
            rtr = max(2e3 * (crit / max(mdot, 1e-300)) * (crit / max(mdot, 1e-300)), 2e3)
            if rtr > rOut { rtr = .infinity }
        }

        let thin = rtr.isFinite ? (rtr <= rin * 1.0001 ? Kerr.efficiency(a: a, q: q, j: j) : 1 - Kerr.circularEL(rtr, a: a, q: q).e) : 0
        let inner = Kerr.efficiency(a: a, q: q, j: 0) - thin   // what the hot flow inside is given
        var eff = thin + max(inner, 0) * min(1, mdot / crit)
        let mdotCgs = max(supply, 0) * mSun / year, LE = eddingtonLuminosity(mSun: m)

        // Fed faster than its own light lets it shine, a disc can't: inside the radius where its luminosity would pass Eddington's, the
        // light's pressure blows part of the gas off and the rest carries its heat in with it, so L = L_Edd (1 + ln(L₀/L_Edd)) for the
        // luminosity L₀ it would have had (Shakura & Sunyaev 1973; Poutanen et al. 2007)
        let L0 = eff * mdotCgs * c * c
        if L0 > LE { eff *= LE * (1 + log(L0 / LE)) / L0 }

        let L = eff * mdotCgs * c * c
        return State(mdot: mdot, truncation: rtr, efficiency: eff, luminosity: L, eddington: L / LE, isco: rin)
    }

    /// The thin disc's scale height over radius where it is thickest, from the radiation pressure that holds up its inner part
    /// (Shakura & Sunyaev 1973, zone A): H = (3/2) (Ṁc²/L_Edd) J(r) r_g, J = 1 − √(r_in/r), independent of the mass and of α. Outside
    /// that zone gas pressure holds it up, H/R ≈ 10⁻³–10⁻²; `floor` stands for that. Above ṁ ≈ 1 the disc turns slim and advective
    /// (Abramowicz et al. 1988) and H/R saturates near 0.3–0.5; this caps it at `cap`.
    public static func thickness(_ s: State, a: Double, q: Double = 0, floor: Double = 0.005, cap: Double = 0.3) -> Double {
        guard s.thinDisc else { return floor }

        let rin = s.truncation, mE = s.mdot / 0.1   // Ṁc²/L_Edd = ṁ / 0.1 (ṁ is in units of L_Edd / 0.1c²)

        // J(r)/r is greatest at r = 9/4 r_in, where J = 1/3
        let hr = 1.5 * mE * (1.0 / 3.0) / (2.25 * rin)

        return min(max(hr, floor), cap)
    }

    /// Electron density of a hot flow, cm⁻³, at r (M), from the self-similar ADAF (Narayan & Yi 1995; Mahadevan 1997):
    /// n_e = 6.3×10¹⁹ α⁻¹ c₁⁻¹ c₃^−½ m⁻¹ ṁ (r/R_S)^−3/2, with c₁ ≈ 0.5, c₃ ≈ 0.3 (their values for a hot flow with little cooling).
    /// The mass falls in at a share of the free-fall speed, so the density is set by ṁ and the hole alone.
    public static func hotDensity(mdot: Double, mSun m: Double, r: Double, alpha: Double = alphaHot) -> Double {
        6.3e19 / (alpha * 0.5 * 0.3.squareRoot()) / m * mdot * pow(r / 2, -1.5)
    }

    /// The thin disc's local structure at r (M; Newtonian, so meant for r ≫ r_in), solved from first principles (Shakura & Sunyaev 1973;
    /// Frank, King & Raine 2002, §5.6): viscosity ν = α c_s H carries Ṁ in, νΣ = Ṁ J / 3π; the heat it makes, D = 3GMṀJ / 8πR³ a face,
    /// diffuses out through optical depth τ = κΣ, T_c⁴ = 3τD / 4σ, with ρ = Σ/H (their conventions); gas and radiation pressure hold it up, ρ c_s² = ρkT/μm_p + aT⁴/3,
    /// H = c_s/Ω; opacity κ = κ_es + 5×10²⁴ ρ T^−7/2 (Kramers). Returns (Σ g/cm², T_c K, H/R, Toomre Q = c_s Ω / πGΣ).
    public static func ring(r: Double, supply: Double, mSun m: Double, rIn: Double, alpha: Double = 0.1)
        -> (sigma: Double, tc: Double, hr: Double, q: Double)? {
        let M = m * mSun, rg = G * M / (c * c), R = r * rg, om = (G * M / (R * R * R)).squareRoot()
        let mdot = supply * mSun / year, J = max(1 - (rIn / r).squareRoot(), 1e-6)
        let K = mdot * J * om / (3 * .pi * alpha)              // Σ c_s² (from νΣ)
        let D = 3 * G * M * mdot * J / (8 * .pi * R * R * R), sb = 5.6704e-5, arad = 7.5657e-15, kmu = 1.380649e-16 / (0.615 * 1.6726e-24)

        func temp(_ sig: Double, _ rho: Double) -> Double {   // T_c⁴ = 3κΣD/4σ, κ depends on T: bisection in ln T
            var lo = log(10.0), hi = log(1e9)

            for _ in 0..<60 {
                let t = exp(0.5 * (lo + hi)), kap = kappaES + 5e24 * rho * pow(t, -3.5)
                if pow(t, 4) > 3 * kap * sig * D / (4 * sb) { hi = 0.5 * (lo + hi) } else { lo = 0.5 * (lo + hi) }
            }

            return exp(0.5 * (lo + hi))
        }

        func residual(_ lnSig: Double) -> (Double, Double, Double, Double) {
            let sig = exp(lnSig), cs2 = K / sig, H = cs2.squareRoot() / om, rho = sig / H, t = temp(sig, rho)
            return (rho * cs2 - (rho * kmu * t + arad * pow(t, 4) / 3), t, H, cs2)
        }

        // more Σ, less c_s² from the viscosity but hotter and denser: the pressure needed and the pressure there cross once
        var lo = log(1e-3), hi = log(1e9)
        guard residual(lo).0 > 0, residual(hi).0 < 0 else { return nil }

        for _ in 0..<80 {
            let mid = 0.5 * (lo + hi)
            if residual(mid).0 > 0 { lo = mid } else { hi = mid }
        }

        let (_, t, H, cs2) = residual(0.5 * (lo + hi)), sig = exp(0.5 * (lo + hi))
        return (sig, t, H / R, cs2.squareRoot() * om / (.pi * G * sig))
    }

    /// Where the thin disc turns self-gravitating, Toomre Q < 1 (M): beyond it the disc can't stay a smooth, steady flow, and breaks
    /// up into clumps and stars (Paczyński 1978; Goodman 2003, who finds this at ~10³–10⁴ r_g around quasars). ∞ if not within 10⁷ M.
    public static func selfGravityRadius(supply: Double, mSun m: Double, a: Double, q: Double = 0, alpha: Double = 0.1) -> Double {
        // (bracketed in steps of ×2, then bisected to 0.1% as before: ~18 vertical-structure solves, not ~120. Toomre's Q of the
        // α-disc falls monotonically outward past its first crossing; a test checks this finds the same radius as the ×1.05 walk)
        let rin = Kerr.isco(a: a, q: q)

        func sg(_ r: Double) -> Bool {
            if let t = ring(r: r, supply: supply, mSun: m, rIn: rin, alpha: alpha) { return t.q < 1 }

            return false
        }

        var prev = 20.0 / 1.05, r = 20.0

        while r < 1e7 {
            if sg(r) {
                var lo = max(prev, 20.0 / 1.05), hi = r
                if lo >= hi || sg(lo) { return selfGravityRadiusWalk(supply: supply, mSun: m, a: a, q: q, alpha: alpha) }   // (not bracketed: the old walk)

                while hi / lo > 1.001 {
                    let mid = (lo * hi).squareRoot()
                    if sg(mid) { hi = mid } else { lo = mid }
                }

                return hi
            }

            prev = r
            r *= 2
        }

        return .infinity
    }

    /// The walk outward in steps of ×1.05 it replaced: kept to check it against
    static func selfGravityRadiusWalk(supply: Double, mSun m: Double, a: Double, q: Double = 0, alpha: Double = 0.1) -> Double {
        let rin = Kerr.isco(a: a, q: q)
        var r = 20.0

        while r < 1e7 {
            if let s = ring(r: r, supply: supply, mSun: m, rIn: rin, alpha: alpha), s.q < 1 {
                var lo = r / 1.05, hi = r   // (to 0.1%)

                for _ in 0..<20 {
                    let mid = (lo * hi).squareRoot()
                    if let t = ring(r: mid, supply: supply, mSun: m, rIn: rin, alpha: alpha), t.q < 1 { hi = mid } else { lo = mid }
                }

                return hi
            }

            r *= 1.05
        }

        return .infinity
    }

    /// The share of the light that a disc's corona gives out, at Eddington ratio λ = L/L_Edd. The hard X-rays' bolometric correction,
    /// K_X = L_bol / L(2–10 keV) = 7.51 [1 + (λ/0.05)^0.61] (Duras et al. 2020, eq. 6 and table 3, 0.31 dex of scatter; fitted down to
    /// λ ~ 0.01), and the corona's whole spectrum, a power law of photon index ≈ 2 (as much in each decade) from 0.1 keV to its cutoff
    /// near 200 keV (Ricci et al. 2018), ln(2000)/ln(5) = 4.7 times what falls in 2–10 keV. It falls as the disc grows brighter: about
    /// half at λ = 0.01, a quarter at 0.1, a tenth at 1.
    public static func coronaFraction(eddington l: Double) -> Double {
        let kx = 7.51 * (1 + pow(max(l, 0) / 0.05, 0.61))
        return min(log(2000.0) / log(5.0) / kx, 1)
    }

    /// The share of a thin disc's heating that comes from its corona, at Eddington ratio λ: the corona gives out a share f of the light
    /// (coronaFraction), half of it down at the disc, of which ~15% is reflected and the rest absorbed and given out again as heat
    /// (George & Fabian 1991); the disc's own share is what is left, 1 − f
    public static func coronaHeating(eddington l: Double) -> Double {
        let f = coronaFraction(eddington: l), down = 0.5 * (1 - 0.15) * f
        return down / (1 - f + down)
    }

    /// The supply that gives a thin disc reaching the ISCO the luminosity `eddington` L_Edd (to set the gas from a measured luminosity)
    public static func supply(forEddington f: Double, mSun m: Double, a: Double, q: Double = 0, j: Double = 0) -> Double {
        f * eddingtonLuminosity(mSun: m) / (Kerr.efficiency(a: a, q: q, j: j) * c * c) * year / mSun
    }
}

private extension Double { var reciprocal: Double { 1 / self } }
