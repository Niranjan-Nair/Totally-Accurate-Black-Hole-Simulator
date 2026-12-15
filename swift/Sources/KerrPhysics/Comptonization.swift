// Synchrotron self-Compton spectrum of the hot flow (the radio view's RIAF/ADAF), from radio to gamma rays.
import Foundation

/// The broadband spectrum of the hot, thick flow the radio view draws: its thermal synchrotron (self-absorbed), its thermal
/// bremsstrahlung, and both inverse-Compton scattered by the same hot thermal electrons, to all orders.
///
/// Method: a Monte Carlo photon calculation in the axisymmetric flow, in flat space (no light bending, redshift or Doppler
/// boosting: the 1-D/averaged treatment that ADAF spectral models use, Narayan & Yi 1995; Manmoto, Mineshige & Kusunose 1997),
/// after Pozdnyakov, Sobol & Sunyaev 1983 (Sov. Sci. Rev. E 2, 189; "PSS83") as grmonty does it (Dolence et al. 2009, ApJS 184, 387):
///  - the light that escapes unscattered (synchrotron with its self-absorption, bremsstrahlung) is the formal solution of the
///    transfer equation along parallel rays, exact however optically thick; τ = τ_abs (Kirchhoff) + τ_es (thermal Compton);
///  - seed photons for scattering are emitted at points drawn in each cell of an (r, θ) grid, in stratified directions, carrying
///    every frequency at once, each attenuated by e^−τ;
///  - the share 1 − e^−τ_es that scatters first is forced to scatter (PSS83's weighting), at a point drawn from where it would:
///    electrons are drawn from the Maxwell–Jüttner distribution and the photon from the Klein–Nishina cross-section in the
///    electron's frame; the scattered packet is followed the same way, order after order, until its energy is negligible;
///  - the scattering coefficient is n σ_T times the thermally averaged Klein–Nishina cross-section (tabulated, as grmonty's hotcross).
/// The plasma (density, T_e by R(β), field from β, the jet sheath) is the shader's `hot()` (Shaders.metal), the same profiles and
/// constants, with the turbulent clumps at their median (1) and without the orbiting hotspot.
public enum Comptonization {
    public static let sigmaT = 6.652_458_732e-25   // cm² (CODATA 2018)
    static let me = Synchrotron.me, c = Synchrotron.c, h = Synchrotron.h, kb = Synchrotron.kb, e = Synchrotron.e

    /// m_e c², erg
    public static let mec2 = Synchrotron.me * Synchrotron.c * Synchrotron.c

    // ── random numbers (SplitMix64: small, fast, splittable per thread) ──
    public struct RNG {
        var s: UInt64
        public init(seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 ^ 0xD1B5_4A32_D192_ED03 }

        /// Uniform in [0, 1)
        public mutating func next() -> Double {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s

            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Double(z >> 11) * 0x1p-53
        }

        /// Uniform in (0, 1]
        mutating func open() -> Double { 1.0 - next() }
    }

    // ── Bessel functions (Abramowitz & Stegun 9.8.1–9.8.8, as Synchrotron.k2) ──
    /// K₁(x)
    public static func k1(_ x: Double) -> Double {
        if x <= 2.0 {
            let t = (x / 3.75) * (x / 3.75)
            let i1 = x * (0.5 + t * (0.87890594 + t * (0.51498869 + t * (0.15084934 + t * (0.02658733 + t * (0.00301532 + t * 0.00032411))))))
            let y = x * x / 4.0

            return log(x / 2.0) * i1 + (1.0 / x) * (1.0 + y * (0.15443144 + y * (-0.67278579 + y * (-0.18156897 + y * (-0.01919402 + y * (-0.00110404 + y * (-0.00004686)))))))
        }

        let y = 2.0 / x
        return exp(-x) / x.squareRoot() * (1.25331414 + y * (0.23498619 + y * (-0.03655620 + y * (0.01504268 + y * (-0.00780353 + y * (0.00325614 + y * (-0.00068245)))))))
    }

    /// Mean Lorentz factor of Maxwell–Jüttner electrons, ⟨γ⟩ = K₁(1/Θ)/K₂(1/Θ) + 3Θ.
    public static func meanGamma(theta: Double) -> Double { k1(1 / theta) / Synchrotron.k2(1 / theta) + 3 * theta }

    /// Exact mean fractional energy gain of a soft photon (Thomson limit, ε ≪ 1/γ) in one scattering off Maxwell–Jüttner electrons,
    /// averaged over scatterings: ⟨Δε/ε⟩ = (4/3)⟨γ²β²⟩ = 4Θ K₃(1/Θ)/K₂(1/Θ), K₃ = K₁ + 4Θ K₂ (Rybicki & Lightman 1979 eq. 7.16
    /// averaged over the distribution). It tends to 4Θ + 16Θ² at both ends (Rybicki & Lightman eq. 7.21; Dermer et al. 1991's A − 1).
    public static func meanGain(theta: Double) -> Double {
        let x = 1 / theta, k2 = Synchrotron.k2(x)
        return 4 * theta * (k1(x) + 4 * theta * k2) / k2
    }

    /// Klein–Nishina total cross-section over σ_T for a photon of energy x = hν/m_e c² in the electron's rest frame
    /// (Rybicki & Lightman eq. 7.5); the Thomson limit's series 1 − 2x + 26x²/5 below 10⁻³ (their 7.6a).
    public static func kleinNishina(_ x: Double) -> Double {
        if x < 1e-3 { return 1 - 2 * x + 5.2 * x * x }

        let l = log1p(2 * x)
        return 0.75 * ((1 + x) / (x * x * x) * (2 * x * (1 + x) / (1 + 2 * x) - l) + l / (2 * x) - (1 + 3 * x) / ((1 + 2 * x) * (1 + 2 * x)))
    }

    // ── Maxwell–Jüttner electrons ──
    /// A Lorentz factor drawn from the Maxwell–Jüttner distribution N(γ) ∝ γ²β e^{−γ/Θ}. Hot (Θ > 0.5): Sobol's method as given by
    /// Pozdnyakov, Sobol & Sunyaev 1983 (η' = −Θ ln ξ₁ξ₂ξ₃ is the momentum γβ, kept if η² − η'² > 1, η = −Θ ln ξ₁ξ₂ξ₃ξ₄); exact for
    /// every Θ but slow when cold, so below that by rejection from the envelope t^½(t+1)(t+2)e^{−t/Θ} (t = γ − 1), a sum of three
    /// gamma distributions, keeping t with probability √(2/(t+2)) (the ratio of N to the envelope).
    public static func sampleGamma(theta: Double, _ g: inout RNG) -> Double {
        if theta > 0.5 {
            while true {
                let p3 = g.open() * g.open() * g.open(), e1 = -theta * log(p3), e2 = -theta * log(p3 * g.open())
                if e2 * e2 - e1 * e1 > 1 { return (1 + e1 * e1).squareRoot() }
            }
        }

        let w1 = 3.323_350_97 * pow(theta, 3.5), w2 = 3 * 1.329_340_39 * pow(theta, 2.5), w3 = 2 * 0.886_226_93 * pow(theta, 1.5)

        while true {
            let u = g.next() * (w1 + w2 + w3), k = u < w1 ? 3 : (u < w1 + w2 ? 2 : 1)   // gamma of shape k + ½
            var t = -log(g.open()) * pow(cos(2 * Double.pi * g.next()), 2)   // (Z²/2: shape ½)
            for _ in 0..<k { t -= log(g.open()) }

            t *= theta
            if g.next() < (2 / (t + 2)).squareRoot() { return 1 + t }
        }
    }

    // ── one Compton scattering ──
    @inline(__always) static func basis(_ k: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let a = abs(k.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        var e1 = a - (a * k).sum() * k

        e1 /= ((e1 * e1).sum()).squareRoot()
        let e2 = SIMD3<Double>(k.y * e1.z - k.z * e1.y, k.z * e1.x - k.x * e1.z, k.x * e1.y - k.y * e1.x)
        return (e1, e2)
    }

    @inline(__always) static func turn(_ k: SIMD3<Double>, cos mu: Double, phi: Double) -> SIMD3<Double> {
        let (e1, e2) = basis(k), s = max(1 - mu * mu, 0).squareRoot()
        return mu * k + s * (cos(phi) * e1 + sin(phi) * e2)
    }

    /// Scatter a photon of energy `eps` (m_e c²) going along unit `k` off thermal electrons of temperature Θ (PSS83; grmonty's
    /// scatter_super_photon): draw the electron (γ from Maxwell–Jüttner, its direction μ = cos∠(v, k) kept with probability
    /// (1 − βμ) σ_KN(ε')/2σ_T, the rate at which it meets the photon), go to its rest frame, draw the scattering angle from
    /// Klein–Nishina's dσ/dΩ ∝ (ε₁/ε')²(ε₁/ε' + ε'/ε₁ − sin²θ) with Compton's ε₁ = ε'/(1 + ε'(1 − cos θ)), and come back.
    /// With `kappa` > 0 the electron is drawn from the κ distribution of width `w` instead (`Kappa.sampleGamma`).
    public static func scatter(eps: Double, k: SIMD3<Double>, theta: Double, kappa: Double = 0, w: Double = 0, _ g: inout RNG) -> (eps: Double, k: SIMD3<Double>) {
        var gam = 1.0, beta = 0.0, mu = 0.0

        for _ in 0..<100_000 {
            gam = kappa > 0 ? Kappa.sampleGamma(kappa: kappa, w: w, &g) : sampleGamma(theta: theta, &g)
            beta = (1 - 1 / (gam * gam)).squareRoot()
            mu = 2 * g.next() - 1

            let d = 1 - beta * mu
            if g.next() < 0.5 * d * kleinNishina(eps * gam * d) { break }
        }

        let v = turn(k, cos: mu, phi: 2 * Double.pi * g.next())

        // into the electron's frame: p' = p + ((γ − 1) p∥ − γβE) v̂, E' = γ(E − β p∥)
        let ep = gam * eps * (1 - beta * mu)
        var kp = eps * k + ((gam - 1) * eps * mu - gam * beta * eps) * v

        kp /= ((kp * kp).sum()).squareRoot()
        var ct = 1.0

        for _ in 0..<100_000 {
            ct = 2 * g.next() - 1
            let r = 1 / (1 + ep * (1 - ct))
            if 2 * g.next() < r * r * (r + 1 / r - (1 - ct * ct)) { break }
        }

        let e1 = ep / (1 + ep * (1 - ct)), k1 = turn(kp, cos: ct, phi: 2 * Double.pi * g.next())

        // and back: E = γ(E' + β p'∥), p = p' + ((γ − 1) p'∥ + γβE') v̂
        let par = (k1 * v).sum(), en = gam * e1 * (1 + beta * par)
        var kn = e1 * k1 + ((gam - 1) * e1 * par + gam * beta * e1) * v

        kn /= ((kn * kn).sum()).squareRoot()
        return (en, kn)
    }

    // ── the thermally averaged Klein–Nishina cross-section (grmonty's hotcross) ──
    /// σ_hot(ε, Θ)/σ_T = ∫ N(γ) dγ ∫ dμ/2 (1 − βμ) σ_KN(εγ(1 − βμ))/σ_T for Maxwell–Jüttner electrons, by quadrature (on demand).
    public static func hotCrossExact(eps: Double, theta: Double) -> Double {
        let (xs, ws) = gaussLegendre
        var num = 0.0, den = 0.0
        let n = 120, l0 = log(1e-4), l1 = log(60.0)

        for i in 0..<n {
            let t = theta * exp(l0 + (Double(i) + 0.5) / Double(n) * (l1 - l0)), gam = 1 + t, beta = (t * (t + 2)).squareRoot() / gam
            let f = gam * (t * (t + 2)).squareRoot() * exp(-t / theta) * t   // N(γ) dγ = N(t) t d ln t
            var s = 0.0

            for j in 0..<xs.count {
                let d = 1 - beta * xs[j]
                s += 0.5 * ws[j] * d * kleinNishina(eps * gam * d)
            }

            num += f * s
            den += f
        }

        return num / den
    }

    static let gaussLegendre: ([Double], [Double]) = {   // 24 nodes on [−1, 1] (Newton on P_n)
        let n = 24
        var x = [Double](), w = [Double]()

        for i in 1...n {
            var z = cos(Double.pi * (Double(i) - 0.25) / (Double(n) + 0.5)), dp = 0.0

            for _ in 0..<100 {
                var p0 = 1.0, p1 = z

                for k in 2...n {
                    let p2 = ((2 * Double(k) - 1) * z * p1 - (Double(k) - 1) * p0) / Double(k)

                    p0 = p1
                    p1 = p2
                }

                dp = Double(n) * (z * p1 - p0) / (z * z - 1)
                let dz = p1 / dp
                z -= dz
                if abs(dz) < 1e-15 { break }
            }

            x.append(z)
            w.append(2 / ((1 - z * z) * dp * dp))
        }

        return (x, w)
    }()

    // the table: log₁₀ε from −10 to 5, log₁₀Θ from −2.5 to 3, by 0.1; clamped outside (σ_T below, Θ's ends)
    static let hcE0 = -10.0, hcT0 = -2.5, hcD = 0.1, hcNE = 151, hcNT = 56
    static let hotTable: [Double] = {
        var t = [Double](repeating: 0, count: 151 * 56)
        DispatchQueue.concurrentPerform(iterations: 56) { j in
            let th = pow(10, hcT0 + Double(j) * hcD)
            var row = [Double](repeating: 0, count: 151)
            for i in 0..<151 { row[i] = log(hotCrossExact(eps: pow(10, hcE0 + Double(i) * hcD), theta: th)) }

            t.withUnsafeMutableBufferPointer { b in for i in 0..<151 { b[j * 151 + i] = row[i] } }
        }

        return t
    }()

    /// σ_hot(ε, Θ)/σ_T from the table (bilinear in logs)
    public static func hotCross(eps: Double, theta: Double) -> Double {
        let le = (log10(max(eps, 1e-300)) - hcE0) / hcD, lt = (log10(theta) - hcT0) / hcD
        if le <= 0 && lt >= 0 && lt <= Double(hcNT - 1) && eps * theta < 1e-9 { return 1 }   // (far into the Thomson limit)

        let fe = min(max(le, 0), Double(hcNE - 1) - 1e-9), ft = min(max(lt, 0), Double(hcNT - 1) - 1e-9)
        let i = Int(fe), j = Int(ft), a = fe - Double(i), b = ft - Double(j)

        return hotTable.withUnsafeBufferPointer { t in
            exp((1 - b) * ((1 - a) * t[j * hcNE + i] + a * t[j * hcNE + i + 1]) + b * ((1 - a) * t[(j + 1) * hcNE + i] + a * t[(j + 1) * hcNE + i + 1]))
        }
    }

    // ── thermal bremsstrahlung ──
    /// Cooling rate by thermal bremsstrahlung, erg cm⁻³ s⁻¹, of a hydrogen plasma of electron density n and Θ_e: electron–ion
    /// (Stepney & Guilbert 1983) plus electron–electron (Svensson 1982), as fitted by Narayan & Yi 1995 (ApJ 452, 710) eqs. 3.4–3.8.
    public static func bremsCooling(n: Double, theta t: Double) -> Double {
        let fei = t < 1 ? 4 * (2 * t / pow(Double.pi, 3)).squareRoot() * (1 + 1.781 * pow(t, 1.34))
                        : 9 * t / (2 * Double.pi) * (log(1.123 * t + 0.48) + 1.5)
        let qee = t < 1 ? 2.56e-22 * n * n * pow(t, 1.5) * (1 + 1.1 * t + t * t - 1.25 * pow(t, 2.5))
                        : 3.40e-22 * n * n * t * (log(1.123 * t) + 1.28)

        return 1.48e-22 * n * n * fei + qee
    }

    /// Its spectrum, erg cm⁻³ s⁻¹ Hz⁻¹ (all directions): ε_ν = q_br (h/kT_e) e^{−hν/kT_e} (Narayan & Yi 1995 eq. 3.21), which
    /// integrates to q_br.
    public static func bremsEmissivity(n: Double, theta: Double, nu: Double) -> Double {
        let kt = theta * mec2
        return bremsCooling(n: n, theta: theta) * h / kt * exp(-h * nu / kt)
    }

    /// Spectral index α (F_ν ∝ ν^−α) of unsaturated Comptonization when τ ≪ 1: each order has a share ≈ τ of the last's photons
    /// at A times their energy, so α = −ln τ / ln A (Rybicki & Lightman 1979 §7.7; Dermer, Liang & Canfield 1991), here with the
    /// exact Thomson-limit A = 1 + 4Θ K₃/K₂.
    public static func powerLawIndex(tau: Double, theta: Double) -> Double { -log(tau) / log(1 + meanGain(theta: theta)) }

    // ── thermal synchrotron, as the shader has it ──
    /// Angle-averaged absorption coefficient, cm⁻¹ (Shaders.metal synchAlpha: Mahadevan, Narayan & Yi 1996's emissivity and
    /// Kirchhoff's law in the Rayleigh–Jeans limit; nothing below Θ = 0.08), as coef · M(x)/ν with coef = n e²/(2√3 c Θ m_e K₂(1/Θ))
    @inline(__always) static func synchM(_ x: Double) -> Double {
        let q = pow(x, 1.0 / 12.0), q2 = q * q, q3 = q2 * q
        return 4.0505 / q2 * (1 + 0.40 / q3 + 0.5316 / (q3 * q3)) * exp(-1.8899 * q2 * q2)
    }

    // ── the medium ──
    /// One or two thermal components at a point (the flow and the jet sheath): electron density cm⁻³, Θ_e, field G; and, where
    /// a component's electrons are κ-distributed instead (`Kappa`), its κ and width w (κ = 0: thermal).
    public struct Cell {
        public var n0 = 0.0, th0 = 1.0, b0 = 0.0, n1 = 0.0, th1 = 1.0, b1 = 0.0
        public var k0 = 0.0, w0 = 0.0, k1 = 0.0, w1 = 0.0
        public init() {}
        public init(n: Double, theta: Double, b: Double) { (n0, th0, b0) = (n, theta, b) }
    }

    /// A medium to send photons through: lengths in units of `lengthCm`, a sink of radius `rIn` (the hole), nothing beyond `rOut`.
    public struct Medium {
        public var rIn: Double, rOut: Double, lengthCm: Double
        public var stepFrac = 0.05, minStep = 0.02
        public var synchrotron = true, bremsstrahlung = true
        public var cell: (SIMD3<Double>) -> Cell

        public init(rIn: Double, rOut: Double, lengthCm: Double, cell: @escaping (SIMD3<Double>) -> Cell) {
            (self.rIn, self.rOut, self.lengthCm, self.cell) = (rIn, rOut, lengthCm, cell)
        }
    }

    // ── the frequency grid: 0.1 dex, with 230 GHz a bin's centre, from 1.15×10⁸ to 2.3×10²² Hz ──
    public static let nuRef = 2.3e11, dex = 0.1, kLo = -34, kHi = 110
    public static var bins: Int { kHi - kLo + 1 }
    public static func nu(bin i: Int) -> Double { nuRef * pow(10, Double(i + kLo) * dex) }

    static func bin(nu: Double) -> Int? {
        let k = Int((log10(nu / nuRef) / dex).rounded()) - kLo
        return k >= 0 && k < bins ? k : nil
    }

    static let binWidth = pow(10, 0.5 * dex) - pow(10, -0.5 * dex)   // Δν/ν

    /// An escaping spectrum, L_ν (erg s⁻¹ Hz⁻¹, into all directions) in the grid's bins.
    public struct Spectrum {
        public var nu: [Double]
        public var synch: [Double], brems: [Double], compton: [Double]

        /// Compton by scattering order: 1, 2, 3, ≥ 4; and the photons (per s) and energy (erg/s) escaping in each, exactly
        public var orders: [[Double]]
        public var orderPhotons = [Double](repeating: 0, count: 4), orderEnergy = [Double](repeating: 0, count: 4)

        /// The unscattered light (synchrotron + bremsstrahlung) seen from Options.inclination, as an isotropic L_ν = 4π D² F_ν
        public var seen: [Double]

        /// Energy (erg/s) Comptonized beyond the grid's top; energy emitted; energy into the hole
        public var overflow = 0.0, emitted = 0.0, swallowed = 0.0

        init() {
            let n = Comptonization.bins

            nu = (0..<n).map { Comptonization.nu(bin: $0) }
            synch = [Double](repeating: 0, count: n)
            brems = synch
            compton = synch
            seen = synch
            orders = [[Double]](repeating: synch, count: 4)
        }

        mutating func add(_ o: Spectrum) {
            for i in 0..<nu.count {
                synch[i] += o.synch[i]
                brems[i] += o.brems[i]
                compton[i] += o.compton[i]
                seen[i] += o.seen[i]
                for k in 0..<4 { orders[k][i] += o.orders[k][i] }
            }

            overflow += o.overflow
            emitted += o.emitted
            swallowed += o.swallowed

            for k in 0..<4 {
                orderPhotons[k] += o.orderPhotons[k]
                orderEnergy[k] += o.orderEnergy[k]
            }
        }

        /// (The tallies hold energy per bin until `finish` divides by the bins' widths.)
        mutating func finish() {
            for i in 0..<nu.count {
                let w = nu[i] * Comptonization.binWidth

                synch[i] /= w
                brems[i] /= w
                compton[i] /= w
                seen[i] /= w
                for k in 0..<4 { orders[k][i] /= w }
            }
        }

        public var total: [Double] { (0..<nu.count).map { synch[$0] + brems[$0] + compton[$0] } }

        /// L_ν at ν, interpolated in log–log between bin centres
        public func lnu(at f: Double) -> Double {
            let t = total, x = log10(f / Comptonization.nuRef) / Comptonization.dex - Double(Comptonization.kLo)
            let i = min(max(Int(x.rounded(.down)), 0), nu.count - 2), a = x - Double(i)
            let l0 = log(max(t[i], 1e-300)), l1 = log(max(t[i + 1], 1e-300))

            return exp(l0 + a * (l1 - l0))
        }

        /// Luminosity between ν₁ and ν₂, erg/s (bins taken flat in L_ν over their width)
        public func band(_ n1: Double, _ n2: Double, _ part: [Double]? = nil) -> Double {
            let t = part ?? total, h = pow(10, 0.5 * Comptonization.dex)
            var s = 0.0

            for i in 0..<nu.count {
                let lo = max(nu[i] / h, n1), hi = min(nu[i] * h, n2)
                if hi > lo { s += t[i] * (hi - lo) }
            }

            return s
        }

        public var luminosity: Double { band(0, .infinity) + overflow }
    }

    /// Run settings: the emission grid (nR log-spaced radii × nTh polar angles in one hemisphere, the other by symmetry), directions
    /// per emission point, about how many Compton packets to follow, the random seed.
    public struct Options {
        public var nR = 128, nTh = 128, nDir = 12, packets = 4_000_000, maxOrders = 60, seed: UInt64 = 1

        /// The unscattered light's rays: directions (in μ = cos i, 0 to 1), impact parameters (log-spaced), angles round each
        public var nMu = 8, nB = 96, nPsi = 48

        /// Degrees from the axis: also the light seen from there (Spectrum.seen)
        public var inclination: Double? = nil

        /// Print how long each part of the solve took
        public var printTimings = false
        public init() {}
    }

    // ── the march along a straight ray ──
    /// The scattering and absorption coefficients (cm⁻¹ over lengthCm: per unit length) at ν for the cell's components
    @inline(__always) static func coeffs(_ c: Cell, eps: Double, nu: Double, synch: Bool, L: Double) -> (s: Double, a: Double, s0: Double) {
        var s0 = 0.0, s1 = 0.0, a = 0.0

        if c.n0 > 0 {
            s0 = c.n0 * sigmaT * hotCross(eps: eps, theta: c.th0) * L
            if synch { a += synchAlphaAny(n: c.n0, b: c.b0, theta: c.th0, kappa: c.k0, w: c.w0, nu: nu) * L }
        }

        if c.n1 > 0 {
            s1 = c.n1 * sigmaT * hotCross(eps: eps, theta: c.th1) * L
            if synch { a += synchAlphaAny(n: c.n1, b: c.b1, theta: c.th1, kappa: c.k1, w: c.w1, nu: nu) * L }
        }

        return (s0 + s1, a, s0)
    }

    /// The absorption coefficient of thermal (κ = 0) or κ electrons, cm⁻¹
    @inline(__always) static func synchAlphaAny(n: Double, b: Double, theta: Double, kappa: Double, w: Double, nu: Double) -> Double {
        if kappa > 0 { return Kappa.pre(n: n, b: b, kappa: kappa, w: w).map { Kappa.alpha($0, nu: nu) } ?? 0 }

        return synchAlpha(n: n, b: b, theta: theta, nu: nu)
    }

    /// Synchrotron (4π j_ν, α_ν) of a component, thermal (`th`) or κ (`kp`)
    @inline(__always) static func synchJA(_ th: (ok: Bool, nuc3: Double, pre: Double), _ kp: Kappa.Pre?, theta: Double, nu: Double) -> (j4: Double, a: Double) {
        if let q = kp { return Kappa.coefficients(q, nu: nu) }

        let a = synchAlphaPre(th, nu: nu)
        return (8 * Double.pi * a * theta * nu * nu * mec2 / (c * c), a)
    }

    /// synchAlpha split in two: what depends on the cell (once), and on the frequency
    @inline(__always) static func synchPre(n: Double, b: Double, theta: Double) -> (ok: Bool, nuc3: Double, pre: Double) {
        if theta < 0.08 || n <= 0 || b <= 0 { return (false, 0, 0) }

        let nuc = e * b / (2 * Double.pi * me * c)
        return (true, 3 * nuc * theta * theta, n * e * e / (2 * 3.0.squareRoot() * c * theta * me * Synchrotron.k2(1 / theta)))
    }

    @inline(__always) static func synchAlphaPre(_ p: (ok: Bool, nuc3: Double, pre: Double), nu: Double) -> Double {
        if !p.ok { return 0 }

        let x = 2 * nu / p.nuc3
        return x > 1e4 ? 0 : p.pre * synchM(x) / nu
    }

    /// The shader's synchAlpha, cm⁻¹
    public static func synchAlpha(n: Double, b: Double, theta: Double, nu: Double) -> Double {
        if theta < 0.08 || n <= 0 || b <= 0 { return 0 }

        let nuc = e * b / (2 * Double.pi * me * c), x = 2 * nu / (3 * nuc * theta * theta)
        if x > 1e4 { return 0 }

        return n * e * e * synchM(x) / (2 * 3.0.squareRoot() * c * nu * theta * me * Synchrotron.k2(1 / theta))
    }

    /// The next step of a ray x0 + s d, from s (the last step's length `prev`, 0 at the start): its length and midpoint, or nil
    /// once the ray has left the medium (or, `captured`, fallen into the sink). Steps are a share of r, clipped where the ray
    /// leaves the outer sphere (the medium ends sharply there: a step running past it would let optically thick light out), and
    /// start a thousandth as long, doubling, so that light emitted next to a sharp edge sees the edge.
    @inline(__always) static func step(_ m: Medium, _ x0: SIMD3<Double>, _ d: SIMD3<Double>, _ s: Double, _ prev: Double,
                                       _ captured: inout Bool) -> (ds: Double, xm: SIMD3<Double>)? {
        let x = x0 + s * d, r2 = (x * x).sum(), xd = (x * d).sum()
        let disc = xd * xd - (r2 - m.rOut * m.rOut)
        if disc <= 0 { return nil }

        let sx = -xd + disc.squareRoot()   // (to the outer sphere)
        if sx <= 1e-9 * m.rOut { return nil }

        var ds = max(m.stepFrac * r2.squareRoot(), m.minStep)

        ds = prev > 0 ? min(ds, 2 * prev) : 1e-3 * ds
        ds = min(ds, sx)

        let xm = x + 0.5 * ds * d

        if (xm * xm).sum() < m.rIn * m.rIn {
            captured = true
            return nil
        }

        return (ds, xm)
    }

    /// Follow a scattered packet: N photons/s of energy eps at x going along d (just scattered there), until its energy is spent.
    static func chain(_ m: Medium, x x0: SIMD3<Double>, d d0: SIMD3<Double>, eps e0: Double, photons n0: Double, order o0: Int,
                      maxOrders: Int, target: Double = .infinity, _ g: inout RNG, _ out: inout Spectrum) {
        var x = x0, d = d0, eps = e0, N = n0, order = o0
        let E0 = n0 * e0

        while order < maxOrders {
            // scatter at x off one of its components, chosen by its share of the scattering
            let cl = m.cell(x)
            let w0 = cl.n0 > 0 ? cl.n0 * hotCross(eps: eps, theta: cl.th0) : 0, w1 = cl.n1 > 0 ? cl.n1 * hotCross(eps: eps, theta: cl.th1) : 0
            if w0 + w1 <= 0 { return }

            let first = g.next() * (w0 + w1) < w0, th = first ? cl.th0 : cl.th1, kk = first ? cl.k0 : cl.k1, kw = first ? cl.w0 : cl.w1

            // a packet that would carry much more than `target` after this scattering goes on as several
            let w = N * eps * mec2 * (1 + meanGain(theta: th)) / target

            if w > 2 {
                let n = min(Int(w), 64)
                for _ in 0..<n { chain(m, x: x, d: d, eps: eps, photons: N / Double(n), order: order, maxOrders: maxOrders, target: target * max(1, w / Double(2 * n)), &g, &out) }

                return
            }

            (eps, d) = scatter(eps: eps, k: d, theta: th, kappa: kk, w: kw, &g)
            order += 1

            let nu = eps * mec2 / h

            // the march: escape with e^−τ; the share that scatters first, forced to (PSS83), at a point drawn from where it does
            var T = 0.0, S = 0.0, next = x, s = 0.0, prev = 0.0, captured = false

            while let (ds, xm) = step(m, x, d, s, prev, &captured) {
                let cl = m.cell(xm)

                if cl.n0 > 0 || cl.n1 > 0 {
                    let k = coeffs(cl, eps: eps, nu: nu, synch: m.synchrotron, L: m.lengthCm)
                    let dt = (k.s + k.a) * ds

                    if dt > 0 {
                        let cc = exp(-T) * (k.s / (k.s + k.a)) * -expm1(-dt)
                        S += cc
                        if cc > 0 && g.next() * S < cc { next = x + (s + g.next() * ds) * d }

                        T += dt
                    }
                }

                s += ds
                prev = ds
                if T > 50 { break }
            }

            let E = N * eps * mec2

            if captured { out.swallowed += E * exp(-T) }
            else {
                out.orderPhotons[min(order, 4) - 1] += N * exp(-T)
                out.orderEnergy[min(order, 4) - 1] += E * exp(-T)

                if let b = bin(nu: nu) {
                    out.compton[b] += E * exp(-T)
                    out.orders[min(order, 4) - 1][b] += E * exp(-T)
                }
                else { out.overflow += E * exp(-T) }
            }

            N *= S
            x = next
            if S <= 0 || N * eps < 1e-9 * E0 { return }
        }
    }

    /// Photons of energy eps (m_e c²) from a point at x0, isotropic, `photons` per second, followed through m by `chains` packets
    /// (for tests: the classic problem of a source inside a uniform sphere). The unscattered light is put in `synch`.
    public static func pointSource(_ m: Medium, x0: SIMD3<Double>, eps: Double, photons: Double, chains: Int, seed: UInt64 = 1) -> Spectrum {
        var out = Spectrum(), g = RNG(seed: seed)
        let nu0 = eps * mec2 / h

        for i in 0..<chains {
            let mu = -1 + 2 * (Double(i) + g.next()) / Double(chains), ph = 2 * Double.pi * g.next(), st = max(1 - mu * mu, 0).squareRoot()
            let d = SIMD3<Double>(st * cos(ph), st * sin(ph), mu), n0 = photons / Double(chains)
            var T = 0.0, S = 0.0, next = x0, s = 0.0, prev = 0.0, captured = false

            while let (ds, xm) = step(m, x0, d, s, prev, &captured) {
                let k = coeffs(m.cell(xm), eps: eps, nu: nu0, synch: m.synchrotron, L: m.lengthCm), dt = (k.s + k.a) * ds

                if dt > 0 {
                    let cc = exp(-T) * (k.s / (k.s + k.a)) * -expm1(-dt)
                    S += cc
                    if cc > 0 && g.next() * S < cc { next = x0 + (s + g.next() * ds) * d }

                    T += dt
                }

                s += ds
                prev = ds
            }

            out.emitted += n0 * eps * mec2
            if !captured, let b = bin(nu: nu0) { out.synch[b] += n0 * eps * mec2 * exp(-T) }
            if S > 0 { chain(m, x: next, d: d, eps: eps, photons: n0 * S, order: 0, maxOrders: 60, &g, &out) }
        }

        out.finish()
        return out
    }

    /// Thermal synchrotron (4π j_ν, j_ν = α_ν 2ν²kT_e/c² as the shader has it; κ electrons' by Pandya et al.) and bremsstrahlung emissivities, erg s⁻¹ cm⁻³ Hz⁻¹
    /// (all directions), of a cell at ν
    @inline(__always) static func emission(_ cl: Cell, nu: Double, _ m: Medium) -> (syn: Double, br: Double) {
        var j = 0.0, q = 0.0

        if cl.n0 > 0 {
            if m.synchrotron && cl.k0 > 0 { j += Kappa.pre(n: cl.n0, b: cl.b0, kappa: cl.k0, w: cl.w0).map { Kappa.coefficients($0, nu: nu).j4 } ?? 0 }
            else if m.synchrotron { j += 8 * Double.pi * synchAlpha(n: cl.n0, b: cl.b0, theta: cl.th0, nu: nu) * nu * nu * cl.th0 * mec2 / (c * c) }
            if m.bremsstrahlung { q += bremsEmissivity(n: cl.n0, theta: cl.th0, nu: nu) }
        }

        if cl.n1 > 0 {
            if m.synchrotron && cl.k1 > 0 { j += Kappa.pre(n: cl.n1, b: cl.b1, kappa: cl.k1, w: cl.w1).map { Kappa.coefficients($0, nu: nu).j4 } ?? 0 }
            else if m.synchrotron { j += 8 * Double.pi * synchAlpha(n: cl.n1, b: cl.b1, theta: cl.th1, nu: nu) * nu * nu * cl.th1 * mec2 / (c * c) }
            if m.bremsstrahlung { q += bremsEmissivity(n: cl.n1, theta: cl.th1, nu: nu) }
        }

        return (j, q)
    }

    /// The escaping spectrum of a medium's own thermal synchrotron and bremsstrahlung, Comptonized. The medium is taken symmetric
    /// about the axis z and the plane z = 0.
    ///  - The light that escapes unscattered is the formal solution of the transfer equation, dI/ds = j/4π − (α + n σ_hot) I, along
    ///    parallel rays through the medium (as the shader's, in flat space): exact however optically thick, for nMu directions to
    ///    the axis (midpoints in μ, the plane's symmetry giving the rest) on an (impact parameter, angle) grid, L_ν = ∫ dμ 4π ∫ I dA.
    ///    `inclination`, if set, adds the isotropic equivalent 4π D² F_ν seen from there (`seen`).
    ///  - The scattered light is Monte Carlo: seed photons emitted at points in an (r, θ) grid, attenuated by absorption, forced to
    ///    scatter (PSS83) and followed through every order (`chain`).
    public static func spectrum(_ m: Medium, _ o: Options = Options()) -> Spectrum {
        let K = bins, nus = (0..<K).map { nu(bin: $0) }, epss = nus.map { h * $0 / mec2 }, dnu = nus.map { $0 * binWidth }
        let r0 = max(m.rIn * 1.01, m.minStep), lr = log(m.rOut / r0), L = m.lengthCm
        var total = Spectrum()
        let lock = NSLock()
        let tS0 = Date(), timing = o.printTimings

        // 1. the unscattered light: rays toward an observer along n = (sin i, 0, cos i), from the far side of the medium
        var mus = (0..<o.nMu).map { (Double($0) + 0.5) / Double(o.nMu) }
        if let inc = o.inclination { mus.append(cos(inc * Double.pi / 180)) }

        let bMin = 1e-3 * m.rOut, lb = log(m.rOut / bMin)
        DispatchQueue.concurrentPerform(iterations: mus.count * o.nB) { job in
            let im = job / o.nB, ib = job % o.nB, mu = mus[im], sn = (1 - mu * mu).squareRoot()
            let nObs = SIMD3<Double>(sn, 0, mu), e1 = SIMD3<Double>(mu, 0, -sn), e2 = SIMD3<Double>(0, 1, 0)
            let ba = ib == 0 ? 0 : bMin * exp(lb * Double(ib - 1) / Double(o.nB - 1)), bb = bMin * exp(lb * Double(ib) / Double(o.nB - 1))
            let b = ((ba * ba + bb * bb) / 2).squareRoot(), dA = Double.pi * (bb * bb - ba * ba) / Double(o.nPsi) * L * L
            var Is = [Double](repeating: 0, count: K), Ib = Is, sy = Is, br = Is

            for ip in 0..<o.nPsi {
                let psi = 2 * Double.pi * (Double(ip) + 0.5) / Double(o.nPsi)
                let p = b * (cos(psi) * e1 + sin(psi) * e2), half = max(m.rOut * m.rOut - b * b, 0).squareRoot()

                for k in 0..<K {
                    Is[k] = 0
                    Ib[k] = 0
                }

                var s = -half

                while s < half {
                    let x = p + s * nObs, r = (x * x).sum().squareRoot()
                    let ds = min(max(m.stepFrac * r, m.minStep), half - s), xm = p + (s + 0.5 * ds) * nObs

                    s += ds

                    if (xm * xm).sum() < m.rIn * m.rIn {   // (the hole swallows what is behind it)
                        for k in 0..<K {
                            Is[k] = 0
                            Ib[k] = 0
                        }

                        continue
                    }

                    let cl = m.cell(xm)
                    if cl.n0 <= 0 && cl.n1 <= 0 { continue }

                    // (what synchAlpha needs of the cell, not the frequency, once a step: K₂(1/θ) was worked out four times a frequency)
                    let sy = m.synchrotron, p0 = synchPre(n: cl.n0, b: cl.b0, theta: cl.th0), p1 = synchPre(n: cl.n1, b: cl.b1, theta: cl.th1)
                    let kp0 = cl.k0 > 0 ? Kappa.pre(n: cl.n0, b: cl.b0, kappa: cl.k0, w: cl.w0) : nil, kp1 = cl.k1 > 0 ? Kappa.pre(n: cl.n1, b: cl.b1, kappa: cl.k1, w: cl.w1) : nil
                    let anyK = kp0 != nil || kp1 != nil

                    for k in 0..<K {
                        let nu = nus[k]
                        var a0 = 0.0, a1 = 0.0, js = 0.0

                        if !anyK {
                            a0 = sy && cl.n0 > 0 ? synchAlphaPre(p0, nu: nu) : 0
                            a1 = sy && cl.n1 > 0 ? synchAlphaPre(p1, nu: nu) : 0
                            js = 8 * Double.pi * (a0 * cl.th0 + a1 * cl.th1) * nu * nu * mec2 / (c * c)
                        } else if sy {   // (κ electrons in the cell: their own j and α, not Kirchhoff's)
                            if cl.n0 > 0 {
                                let q = synchJA(p0, kp0, theta: cl.th0, nu: nu)

                                a0 = q.a
                                js += q.j4
                            }

                            if cl.n1 > 0 {
                                let q = synchJA(p1, kp1, theta: cl.th1, nu: nu)

                                a1 = q.a
                                js += q.j4
                            }
                        }

                        var em = (syn: js, br: 0.0)

                        if m.bremsstrahlung {
                            if cl.n0 > 0 { em.br += bremsEmissivity(n: cl.n0, theta: cl.th0, nu: nu) }
                            if cl.n1 > 0 { em.br += bremsEmissivity(n: cl.n1, theta: cl.th1, nu: nu) }
                        }

                        let sc = (cl.n0 > 0 ? cl.n0 * sigmaT * hotCross(eps: epss[k], theta: cl.th0) : 0) + (cl.n1 > 0 ? cl.n1 * sigmaT * hotCross(eps: epss[k], theta: cl.th1) : 0)
                        let cf = (s: sc * L, a: (a0 + a1) * L)
                        let kap = cf.s + cf.a, dt = kap * ds

                        if dt < 1e-6 {
                            Is[k] = Is[k] * (1 - dt) + em.syn / (4 * Double.pi) * ds * L
                            Ib[k] = Ib[k] * (1 - dt) + em.br / (4 * Double.pi) * ds * L
                        } else {
                            let a = exp(-dt), f = -expm1(-dt) / kap * L / (4 * Double.pi)

                            Is[k] = Is[k] * a + em.syn * f
                            Ib[k] = Ib[k] * a + em.br * f
                        }
                    }
                }

                for k in 0..<K {
                    sy[k] += Is[k] * dA
                    br[k] += Ib[k] * dA
                }
            }

            var out = Spectrum()

            if im < o.nMu {   // L_ν = ∫₀¹ dμ 4π ∫ I dA, as energy per bin
                for k in 0..<K {
                    out.synch[k] = 4 * Double.pi * sy[k] / Double(o.nMu) * dnu[k]
                    out.brems[k] = 4 * Double.pi * br[k] / Double(o.nMu) * dnu[k]
                }
            } else {
                for k in 0..<K { out.seen[k] = 4 * Double.pi * (sy[k] + br[k]) * dnu[k] }
            }

            lock.lock()
            total.add(out)
            lock.unlock()
        }

        // 2. the scattered light. Every seed ray is marched; what each of its frequencies would scatter, E = L S (1 + ⟨Δε/ε⟩) by
        // where it scatters, is followed by packets of about the same energy E₀ (Russian roulette below, splitting above: the
        // heavy packets from the hottest gas near the hole would otherwise make the X-rays come in a few lumps). A first pass
        // without the chains finds E₀ = ΣE / packets.
        if timing { print(String(format: "sed stage 1 (unscattered): %.2f s", Date().timeIntervalSince(tS0))) }

        let sites = o.nR * o.nTh, chunks = min(sites, 256)
        var sumE = 0.0

        for pass in 0..<2 {
            let tP = Date()
            defer { if timing { print(String(format: "sed pass %d: %.2f s", pass, Date().timeIntervalSince(tP))) } }
            let e0 = sumE / Double(o.packets)

            DispatchQueue.concurrentPerform(iterations: chunks) { (ci: Int) -> Void in
                var out = Spectrum(), mySum = 0.0
                var T = [Double](repeating: 0, count: K), S = T, Lk = T, next = [SIMD3<Double>](repeating: .zero, count: K)

                // (pass 0 only sets the packets' energy E₀, which decides how finely the energy is split, not what it adds up to: every
                // 16th site's estimate, ×16, serves, at a sixteenth of the marching)
                for site in stride(from: ci, to: sites, by: pass == 0 ? chunks * 16 : chunks) {
                    var g = RNG(seed: o.seed &* 1_000_003 &+ UInt64(site))
                    let ir = site / o.nTh, it = site % o.nTh

                    // a point in the cell, drawn uniformly in its volume; the cell's volume (both hemispheres)
                    let ra = r0 * exp(lr * Double(ir) / Double(o.nR)), rb = r0 * exp(lr * Double(ir + 1) / Double(o.nR))
                    let ca = cos(0.5 * Double.pi * Double(it) / Double(o.nTh)), cb = cos(0.5 * Double.pi * Double(it + 1) / Double(o.nTh))
                    let ra3: Double = ra * ra * ra, rb3: Double = rb * rb * rb, L3: Double = L * L * L
                    let u1: Double = g.next(), u2: Double = g.next()
                    let r: Double = cbrt(ra3 + u1 * (rb3 - ra3)), ct: Double = cb + u2 * (ca - cb)
                    let vol: Double = 4 * Double.pi / 3 * (rb3 - ra3) * (ca - cb) * L3
                    let x0 = SIMD3<Double>(r * (1 - ct * ct).squareRoot(), 0, r * ct)
                    let cl = m.cell(x0)
                    if cl.n0 <= 0 && cl.n1 <= 0 { continue }

                    // what it emits into each direction, erg/s in each bin
                    var kMax = 0

                    for k in 0..<K {
                        let em = emission(cl, nu: nus[k], m)
                        Lk[k] = (em.syn + em.br) * vol * dnu[k] / Double(o.nDir)
                        if Lk[k] > 0 { kMax = k + 1 }
                        if pass == 1 { out.emitted += Lk[k] * Double(o.nDir) }
                    }
                    if kMax == 0 { continue }

                    for id in 0..<o.nDir {
                        let mu = -1 + 2 * (Double(id) + g.next()) / Double(o.nDir), ph = 2 * Double.pi * g.next(), st = max(1 - mu * mu, 0).squareRoot()
                        let d = SIMD3<Double>(st * cos(ph), st * sin(ph), mu)

                        for k in 0..<kMax {
                            T[k] = 0
                            S[k] = 0
                        }

                        var s = 0.0, prev = 0.0, captured = false

                        while let (ds, xm) = step(m, x0, d, s, prev, &captured) {
                            let c2 = m.cell(xm)

                            if c2.n0 > 0 || c2.n1 > 0 {
                                let sy = m.synchrotron, q0 = synchPre(n: c2.n0, b: c2.b0, theta: c2.th0), q1 = synchPre(n: c2.n1, b: c2.b1, theta: c2.th1)
                                let kq0 = c2.k0 > 0 ? Kappa.pre(n: c2.n0, b: c2.b0, kappa: c2.k0, w: c2.w0) : nil, kq1 = c2.k1 > 0 ? Kappa.pre(n: c2.n1, b: c2.b1, kappa: c2.k1, w: c2.w1) : nil

                                for k in 0..<kMax where Lk[k] > 0 {
                                    let sc = (c2.n0 > 0 ? c2.n0 * sigmaT * hotCross(eps: epss[k], theta: c2.th0) : 0) + (c2.n1 > 0 ? c2.n1 * sigmaT * hotCross(eps: epss[k], theta: c2.th1) : 0)
                                    let ab = sy ? (c2.n0 > 0 ? (kq0.map { Kappa.alpha($0, nu: nus[k]) } ?? synchAlphaPre(q0, nu: nus[k])) : 0)
                                                + (c2.n1 > 0 ? (kq1.map { Kappa.alpha($0, nu: nus[k]) } ?? synchAlphaPre(q1, nu: nus[k])) : 0) : 0
                                    let cf = (s: sc * L, a: ab * L), dt = (cf.s + cf.a) * ds
                                    if dt <= 0 { continue }

                                    let cc = exp(-T[k]) * (cf.s / (cf.s + cf.a)) * -expm1(-dt)
                                    S[k] += cc
                                    if cc > 0 && g.next() * S[k] < cc { next[k] = x0 + (s + g.next() * ds) * d }

                                    T[k] += dt
                                }
                            }

                            s += ds
                            prev = ds
                        }

                        for k in 0..<kMax where Lk[k] > 0 {
                            if captured && pass == 1 { out.swallowed += Lk[k] * exp(-T[k]) }
                            if S[k] <= 0 { continue }

                            let c3 = m.cell(next[k]), th = c3.n0 >= c3.n1 ? c3.th0 : c3.th1
                            let E = Lk[k] * S[k] * (1 + meanGain(theta: th))

                            if pass == 0 {
                                mySum += E
                                continue
                            }

                            // E/E₀ packets: a whole number of them, or one with that chance
                            let want = E / e0, n = want >= 1 ? min(Int(want.rounded()), 4096) : (g.next() < want ? 1 : 0)
                            if n == 0 { continue }

                            let N = Lk[k] / (h * nus[k]) * S[k] / (want >= 1 ? Double(n) : want)
                            for _ in 0..<n { chain(m, x: next[k], d: d, eps: epss[k], photons: N, order: 0, maxOrders: o.maxOrders, target: 2 * e0, &g, &out) }
                        }
                    }
                }

                lock.lock()
                total.add(out)
                sumE += pass == 0 ? 16 * mySum : mySum
                lock.unlock()
            }
        }

        total.finish()
        return total
    }

    // ── the hot flow of the radio view ──
    /// The plasma of the shader's `hot()` (Shaders.metal): n = n_e0 r^−1.1 e^{−s²/2} (s = z/(H r)), emptied inside the jet funnel's
    /// wall R_w = 1.6 r_H √(1 + |z|/r_H) and beyond the supply's edge; β = max(β₀ e^{−s²}, min(0.3, β₀)); Θ_p =
    /// (H/r)² / r; T_p/T_e = R(β) (Mościbrodzka, Falcke & Shiokawa 2016); B² / 8π = n m_p c² Θ_p (1 + 1/R) / β; inside the ISCO
    /// the density thinned by 0.5/(0.5 − u^r) of the plunge (Cunningham 1975), the field not. The jet sheath: n = JET 0.02 n_e0 r⁻²
    /// e^{−w²/2}, w = (R − R_w)/(0.3 R_w), above |z| = r_H, with β = 0.1. Nothing inside 1.01 r_H or beyond rMax (HOTRMAX).
    public struct HotFlow {
        public var ne0: Double, h: Double, beta0: Double, rHigh: Double, rLow: Double

        /// Spin, charge; the sheath's density scale (the shader's JET: the preset's jet × the Blandford–Znajek power factor)
        public var a: Double, q: Double, jet: Double

        /// The supply's edge (HOTOUT; .infinity: none), the flow's outer radius (HOTRMAX), the hole's mass in suns
        public var hotOut: Double, rMax: Double, mSun: Double

        /// κ electrons (nil: thermal everywhere, as the shader)
        public var kappa: KappaModel? = nil
        let rh: Double, rin: Double, ei: Double, li: Double

        public init(ne0: Double, h: Double = 0.5, beta0: Double = 10, rHigh: Double, rLow: Double = 1, a: Double, q: Double = 0,
                    jet: Double, hotOut: Double = .infinity, rMax: Double = 60, mSun: Double) {
            (self.ne0, self.h, self.beta0, self.rHigh, self.rLow, self.a, self.q, self.jet) = (ne0, h, beta0, rHigh, rLow, a, q, jet)
            (self.hotOut, self.rMax, self.mSun) = (hotOut, rMax, mSun)
            rh = Kerr.horizon(a: a, q: q)
            rin = Kerr.isco(a: a, q: q)
            (ei, li) = Kerr.circularEL(rin, a: a, q: q)
        }

        static func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
            let t = min(max((x - e0) / (e1 - e0), 0), 1)
            return t * t * (3 - 2 * t)
        }

        func thermal(n: Double, beta: Double, r: Double) -> (theta: Double, b: Double) {
            let thp = h * h / r, R = Synchrotron.rBeta(beta, rHigh: rHigh, rLow: rLow)
            return (thp * (Synchrotron.mp / Synchrotron.me) / R, (8 * Double.pi * n * Synchrotron.mp * c * c * thp * (1 + 1 / R) / beta).squareRoot())
        }

        public func cell(_ x: SIMD3<Double>) -> Cell {
            var out = Cell()
            let r = (x * x).sum().squareRoot()
            if r < rh * 1.01 || r > rMax { return out }

            let z = abs(x.z), s = x.z / (h * r), rw = 1.6 * rh * (1 + z / rh).squareRoot(), rc = max(r * r - z * z, 0).squareRoot()
            var n = ne0 * pow(r, -1.1) * exp(-0.5 * s * s) * HotFlow.smooth(0.8 * rw, 1.2 * rw, rc)

            n *= hotOut > 0 ? (hotOut.isFinite ? 1 - HotFlow.smooth(0.8 * hotOut, 1.2 * hotOut, r) : 1) : 0

            if n > 0 {
                let beta = max(beta0 * exp(-s * s), min(0.3, beta0)), tb = thermal(n: n, beta: beta, r: r)

                if r < rin {   // (Kerr.plungeUr, with the ISCO's E and L kept)
                    let r2 = r * r, a2 = a * a, dl = r2 - 2 * r + a2 + q * q, aa = ei * (r2 + a2) - a * li, lae = li - a * ei
                    let ur = -max(aa * aa - dl * (r2 + lae * lae), 0).squareRoot() / r2

                    n *= 0.5 / (0.5 - ur)
                }

                (out.n0, out.th0, out.b0) = (n, tb.theta, tb.b)
                if let km = kappa, !km.jetOnly, let el = km.electrons(n: n, theta: tb.theta, b: tb.b, beta: beta, r: r) { (out.k0, out.w0) = el }
            }

            if jet > 0 && z > rh && hotOut > rin {
                let w = (rc - rw) / (0.3 * rw), ns = jet * 0.02 * ne0 / (r * r) * exp(-0.5 * w * w)

                if ns > 0 {
                    let tb = thermal(n: ns, beta: 0.1, r: r)
                    (out.n1, out.th1, out.b1) = (ns, tb.theta, tb.b)
                    if let km = kappa, let el = km.electrons(n: ns, theta: tb.theta, b: tb.b, beta: 0.1, r: r) { (out.k1, out.w1) = el }
                }
            }

            return out
        }

        public var medium: Medium {
            let f = self
            var m = Medium(rIn: rh, rOut: rMax, lengthCm: Synchrotron.rgSun * mSun) { f.cell($0) }

            m.stepFrac = 0.04
            m.minStep = 0.02
            return m
        }

        /// The Thomson depth along the midplane from 1.01 r_H out to rMax (a diagnostic)
        public var midplaneTau: Double {
            var t = 0.0, r = rh * 1.01

            while r < rMax {
                let c = cell(SIMD3(r, 0, 0)), dr = 0.01 * r

                t += (c.n0 + c.n1) * sigmaT * dr * Synchrotron.rgSun * mSun
                r += dr
            }

            return t
        }
    }
}

// ── κ-distribution electrons: a non-thermal tail (opt-in; `--kappa`) ──
extension Comptonization {
    /// Electrons in a relativistic κ distribution (Xiao 2006; Pandya et al. 2016 eq. 9), dn/dγ = N γ (γ² − 1)^½ (1 + (γ − 1)/κw)^−(κ+1):
    /// a thermal-like core of width w and a power-law tail dn/dγ ∝ γ^−(κ−1) (p = κ − 1); κ → ∞ is Maxwell–Jüttner at Θ = w.
    ///  - synchrotron emission and absorption: the fitting formulae of Pandya, Zhang, Chandra & Gammie 2016 (ApJ 822, 34; arXiv
    ///    1602.08749 §5.3, Stokes I; as symphony's kappa_fits.c and ipole), averaged here over the angle to the field (tabulated);
    ///  - κ from the plasma: the PIC fit of Ball, Sironi & Özel 2018 (ApJ 862, 80, eq. 5), p = A + B tanh(Cβ), A = 1.8 + 0.7/√σ,
    ///    B = 3.7 σ^−0.19, C = 23.4 σ^0.26, κ = p + 1, as Davelaar et al. 2019 (A&A 632, A2, eq. 7) and Fromm et al. 2022 (A&A 660,
    ///    A107, eq. 7) use it with the GRMHD σ = b²/ρ and plasma β;
    ///  - the width: Davelaar et al. 2019 eqs. 3–6 (Fromm et al. 2022 eq. 6), the κ electrons' energy 3κ/(κ − 3) n w = 3 n Θ_e +
    ///    ε̃ B²/8π, so w = (κ − 3)/κ Θ_e + ε̃ (κ − 3)/(6κ) (m_p/m_e) σ, ε̃ = ε ½(1 + tanh(r − r_inj));
    ///  - only where 3 < κ ≤ 8 (Fromm et al. 2022 §2.3, the fits' range); thermal elsewhere;
    ///  - Compton scattering: the electron is drawn from the κ distribution (`sampleGamma`, in `scatter`), so the scattered spectrum
    ///    is the κ electrons'; the scattering rate stays the thermal σ_hot(ε, Θ_e) table (the same in the Thomson limit, n σ_T; it
    ///    differs only by Klein–Nishina, for εγ ≳ 1).
    public enum Kappa {
        public static let kMin = 3.0, kMax = 8.0
        static let mpme = Synchrotron.mp / Synchrotron.me

        /// κ from the magnetisation σ and plasma β (Ball, Sironi & Özel 2018 eq. 5, κ = p + 1)
        public static func ball(sigma: Double, beta: Double) -> Double {
            2.8 + 0.7 / sigma.squareRoot() + 3.7 * pow(sigma, -0.19) * tanh(23.4 * pow(sigma, 0.26) * beta)
        }

        /// The distribution's width w (Davelaar et al. 2019 eq. 5–6): thermal energy, plus a share ε̃ of the magnetic energy
        public static func width(kappa k: Double, thetaE: Double, sigma: Double, eps: Double, r: Double, rInj: Double) -> Double {
            let et = eps * 0.5 * (1 + tanh(r - rInj))
            return (k - 3) / k * thetaE + et * (k - 3) / (6 * k) * mpme * sigma
        }

        // ── Pandya et al. 2016's fits (Stokes I) ──
        /// J_lo = X^⅓ sinθ · jLo, J_hi = X^−(κ−2)/2 sinθ · jHi, bridged as (J_lo^−x + J_hi^−x)^−1/x, x = 3κ^−3/2
        public static func jLo(_ k: Double) -> Double { 4 * Double.pi * exp(lgamma(k - 4.0 / 3) - lgamma(k - 2)) / pow(3, 7.0 / 3) }
        public static func jHi(_ k: Double) -> Double { pow(3, (k - 1) / 2) * (k - 2) * (k - 1) / 4 * tgamma(k / 4 - 1.0 / 3) * tgamma(k / 4 + 4.0 / 3) }
        public static func xJ(_ k: Double) -> Double { 3 * pow(k, -1.5) }

        /// A_lo = X^−⅔ · aLo, A_hi = X^−(1+κ)/2 · aHi, bridged with x = (−7/4 + 8κ/5)^−43/50
        public static func aLo(_ k: Double, w: Double) -> Double {
            pow(3, 1.0 / 6) * (10.0 / 41) * 2 * Double.pi * (k - 2) * (k - 1) * k / (3 * k - 1) * tgamma(5.0 / 3) * lowCore(k, w: w)
        }

        public static func aHi(_ k: Double, w: Double) -> Double {
            pow(Double.pi, 1.5) / 3 * (k - 2) * (k - 1) * k / pow(w * k, 3) * (2 * tgamma(2 + k / 2) / (2 + k) - 1) * (pow(3 / k, 19.0 / 4) + 0.6)
        }
        public static func xA(_ k: Double) -> Double { pow(-1.75 + 1.6 * k, -43.0 / 50) }

        /// ₂F₁(a, b; c; z) by its series (|z| < 1)
        public static func hyp2f1Series(_ a: Double, _ b: Double, _ c: Double, _ z: Double) -> Double {
            var s = 1.0, t = 1.0

            for n in 0..<100_000 {
                let d = Double(n)

                t *= (a + d) * (b + d) / ((c + d) * (d + 1)) * z
                s += t
                if abs(t) < 1e-16 * abs(s) && n > 2 { break }
            }

            return s
        }

        /// (κw)^{κ−10/3} ₂F₁(κ − ⅓, κ + 1; κ + ⅔; −κw), the absorptivity's low-frequency factor. For κw < ½ the series; beyond, the
        /// connection to 1/(1 − z) (Abramowitz & Stegun 15.3.7, as symphony and ipole), whose first part is a closed form here
        /// (its ₂F₁(a, c − b; a − b + 1) has c − b = a − b + 1 = −⅓, so it is (1 − y)^−a): T₁ (κw)^−3 + T₂ (κw)^{κ−10/3} (1 + κw)^−(κ+1)
        /// ₂F₁(κ + 1, 1; 7/3; 1/(1 + κw)), T₁ = Γ(c)Γ(⁴⁄₃)/Γ(b), T₂ = Γ(c)Γ(−⁴⁄₃)/(Γ(a)Γ(−⅓)).
        public static func lowCore(_ k: Double, w: Double, transform: Bool? = nil) -> Double {
            let K = k * w, a = k - 1.0 / 3, b = k + 1, c = k + 2.0 / 3
            if !(transform ?? (K >= 0.5)) { return pow(K, k - 10.0 / 3) * hyp2f1Series(a, b, c, -K) }

            let t1 = exp(lgamma(c) - lgamma(b)) * tgamma(4.0 / 3)
            let t2 = exp(lgamma(c) - lgamma(a)) * tgamma(-4.0 / 3) / tgamma(-1.0 / 3)
            let y = 1 / (1 + K)

            return t1 / (K * K * K) + t2 * exp((k - 10.0 / 3) * log(K) - (k + 1) * log1p(K)) * hyp2f1Series(b, 1, 7.0 / 3, y)
        }

        /// Pandya's dimensionless J_I and A_I at X_κ = ν/ν_κ, ν_κ = ν_c (wκ)² sinθ
        public static func J(x: Double, sinTheta s: Double, kappa k: Double) -> Double {
            let lo = s * jLo(k) * cbrt(x), r = jLo(k) / jHi(k) * pow(x, (3 * k - 4) / 6), xj = xJ(k)
            return lo * pow(1 + pow(r, xj), -1 / xj)
        }

        public static func A(x: Double, kappa k: Double, w: Double) -> Double {
            let lo = aLo(k, w: w), r = lo / aHi(k, w: w) * pow(x, (3 * k - 1) / 6), xa = xA(k)
            return lo * pow(x, -2.0 / 3) * pow(1 + pow(r, xa), -1 / xa)
        }
        static func nuc(_ b: Double) -> Double { e * b / (2 * Double.pi * me * c) }

        /// j_ν (erg s⁻¹ cm⁻³ Hz⁻¹ sr⁻¹) and α_ν (cm⁻¹) at angle θ to the field (Pandya et al. 2016 eqs. 29–30)
        public static func emissivity(n: Double, b: Double, kappa k: Double, w: Double, nu: Double, sinTheta s: Double) -> Double {
            let nc = nuc(b)
            return n * e * e * nc / c * J(x: nu / (nc * w * w * k * k * s), sinTheta: s, kappa: k)
        }

        public static func absorptivity(n: Double, b: Double, kappa k: Double, w: Double, nu: Double, sinTheta s: Double) -> Double {
            n * e * e / (nu * me * c) * A(x: nu / (nuc(b) * w * w * k * k * s), kappa: k, w: w)
        }

        // ── averaged over the angle to the field (a tangled field, as the thermal coefficients here are): tables ──
        /// J̄(Y, κ) = ∫₀^{π/2} sinθ J(Y/sinθ, θ) dθ, Ḡ(u, κ) = ∫₀^{π/2} sinθ G(u/sinθ) dθ with G(v) = v^−⅔ (1 + v^{x(3κ−1)/6})^−1/x: then
        /// ᾱ = n e²/(ν m c) A_lo s^⅔ Ḡ(sY), s = (A_lo/A_hi)^{6/(3κ−1)}, Y = ν/(ν_c (wκ)²). Logs, on κ 3 … 8 by 0.025 and log₁₀ 10⁻¹⁰ … 10¹²
        /// by 0.05; beyond, the asymptotic slopes.
        static let tK0 = 3.0, tDK = 0.025, tNK = 201, tL0 = -10.0, tDL = 0.05, tNL = 441
        static let thetaNodes: ([Double], [Double]) = {   // Gauss–Legendre on [0, π/2], 64 nodes: (sinθ, weight × sinθ)
            let n = 64
            var x = [Double](), w = [Double]()

            for i in 1...n {
                var z = cos(Double.pi * (Double(i) - 0.25) / (Double(n) + 0.5)), dp = 0.0

                for _ in 0..<100 {
                    var p0 = 1.0, p1 = z

                    for k in 2...n {
                        let p2 = ((2 * Double(k) - 1) * z * p1 - (Double(k) - 1) * p0) / Double(k)

                        p0 = p1
                        p1 = p2
                    }

                    dp = Double(n) * (z * p1 - p0) / (z * z - 1)
                    let dz = p1 / dp
                    z -= dz
                    if abs(dz) < 1e-15 { break }
                }

                let th = Double.pi / 4 * (z + 1), s = sin(th)

                x.append(s)
                w.append(Double.pi / 4 * 2 / ((1 - z * z) * dp * dp) * s)
            }

            return (x, w)
        }()

        static func gFunc(_ v: Double, _ k: Double) -> Double {
            let xa = xA(k)
            return pow(v, -2.0 / 3) * pow(1 + pow(v, xa * (3 * k - 1) / 6), -1 / xa)
        }

        /// The averages by quadrature (what the tables hold)
        public static func jAvgExact(y: Double, kappa k: Double) -> Double {
            let (s, w) = thetaNodes
            var t = 0.0
            for i in 0..<s.count { t += w[i] * J(x: y / s[i], sinTheta: s[i], kappa: k) }

            return t
        }

        public static func gAvgExact(u: Double, kappa k: Double) -> Double {
            let (s, w) = thetaNodes
            var t = 0.0
            for i in 0..<s.count { t += w[i] * gFunc(u / s[i], k) }

            return t
        }

        static let tables: (j: [Double], g: [Double]) = {
            // (each thread writes its own rows through pointers taken once: making the arrays writable from every thread raced, and
            // when copy-on-write split tg from tj mid-race it crashed: "initialize overlapping range")
            let bj = UnsafeMutableBufferPointer<Double>.allocate(capacity: tNK * tNL), bg = UnsafeMutableBufferPointer<Double>.allocate(capacity: tNK * tNL)

            defer {
                bj.deallocate()
                bg.deallocate()
            }

            DispatchQueue.concurrentPerform(iterations: tNK) { ik in
                let k = tK0 + Double(ik) * tDK
                for il in 0..<tNL {
                    let y = pow(10, tL0 + Double(il) * tDL)

                    bj[ik * tNL + il] = log(jAvgExact(y: y, kappa: k))
                    bg[ik * tNL + il] = log(gAvgExact(u: y, kappa: k))
                }
            }

            return (Array(bj), Array(bg))
        }()

        /// ln of a table at (κ, log₁₀ y), bilinear, extended beyond log y's ends along the asymptotic slopes lo, hi (d ln/d ln y)
        @inline(__always) static func look(_ t: [Double], _ k: Double, _ ly: Double, lo: Double, hi: Double) -> Double {
            let fk = min(max((k - tK0) / tDK, 0), Double(tNK - 1) - 1e-9), ik = Int(fk), ak = fk - Double(ik)
            var fl = (ly - tL0) / tDL, extra = 0.0

            if fl < 0 {
                extra = lo * fl * tDL * M_LN10
                fl = 0
            }

            if fl > Double(tNL - 1) {
                extra = hi * (fl - Double(tNL - 1)) * tDL * M_LN10
                fl = Double(tNL - 1) - 1e-9
            }

            let il = min(Int(fl), tNL - 2), al = fl - Double(il)
            return t.withUnsafeBufferPointer { b in
                let i0 = ik * tNL + il, i1 = i0 + tNL
                return (1 - ak) * ((1 - al) * b[i0] + al * b[i0 + 1]) + ak * ((1 - al) * b[i1] + al * b[i1 + 1])
            } + extra
        }

        /// Angle-averaged J̄ and Ḡ, from the tables
        public static func jAvg(y: Double, kappa k: Double) -> Double { exp(look(tables.j, k, log10(y), lo: 1.0 / 3, hi: -(k - 2) / 2)) }
        public static func gAvg(u: Double, kappa k: Double) -> Double { exp(look(tables.g, k, log10(u), lo: -2.0 / 3, hi: -(k + 1) / 2)) }

        /// What a cell's κ component needs, once: 4π j̄_ν = j4 J̄(ys ν), ᾱ_ν = an/ν Ḡ(us ν)
        public struct Pre { public var k = 0.0, j4 = 0.0, ys = 0.0, an = 0.0, us = 0.0 }

        public static func pre(n: Double, b: Double, kappa k: Double, w: Double) -> Pre? {
            if k <= 0 || n <= 0 || b <= 0 || w <= 0 { return nil }

            let nc = nuc(b), ys = 1 / (nc * w * w * k * k), lo = aLo(k, w: w), s = pow(lo / aHi(k, w: w), 6 / (3 * k - 1))
            return Pre(k: k, j4: 4 * Double.pi * n * e * e * nc / c, ys: ys, an: n * e * e / (me * c) * lo * pow(s, 2.0 / 3), us: s * ys)
        }

        /// (4π j̄_ν, ᾱ_ν), erg s⁻¹ cm⁻³ Hz⁻¹ and cm⁻¹
        @inline(__always) public static func coefficients(_ p: Pre, nu: Double) -> (j4: Double, a: Double) {
            (p.j4 * jAvg(y: p.ys * nu, kappa: p.k), p.an / nu * gAvg(u: p.us * nu, kappa: p.k))
        }

        /// ᾱ_ν alone (the absorption-only paths: no emissivity lookup)
        @inline(__always) public static func alpha(_ p: Pre, nu: Double) -> Double { p.an / nu * gAvg(u: p.us * nu, kappa: p.k) }

        // ── the electrons themselves (for Compton scattering) ──
        /// A Lorentz factor from the κ distribution: t = γ − 1 = κw u, u drawn from the Lomax envelope ∝ (1 + u)^−(κ−1) (inverse CDF),
        /// kept with probability (1 + t)√(t(t + 2)) / (max(1, κw)² (1 + u)²) ≤ 1 (needs κ > 2)
        public static func sampleGamma(kappa k: Double, w: Double, _ g: inout RNG) -> Double {
            let K = k * w, m2 = max(1, K) * max(1, K)

            for _ in 0..<1_000_000 {
                let u = pow(g.open(), -1 / (k - 2)) - 1, t = K * u
                if g.next() * m2 * (1 + u) * (1 + u) < (1 + t) * (t * (t + 2)).squareRoot() { return 1 + t }
            }

            return 1 + K
        }

        /// ⟨γ⟩ by quadrature (in ln t, out to 10¹⁴ κw): for κw ≫ 1 it is 3κw/(κ − 3) (Davelaar et al. 2019 eq. 3)
        public static func meanGamma(kappa k: Double, w: Double) -> Double {
            let K = k * w, l0 = log(1e-8 * min(K, 1)), l1 = log(1e14 * max(K, 1)), n = 20_000
            var s0 = 0.0, s1 = 0.0

            for i in 0..<n {
                let t = exp(l0 + (Double(i) + 0.5) / Double(n) * (l1 - l0))
                let f = (1 + t) * (t * (t + 2)).squareRoot() * exp(-(k + 1) * log1p(t / K)) * t

                s0 += f
                s1 += f * (1 + t)
            }

            return s1 / s0
        }
    }

    /// Where the κ electrons go, and the free parameter of their width
    public struct KappaModel {
        /// ε: the share of the magnetic energy given to the electrons beyond r_inj (Davelaar et al. 2019: 0 and 0.015 with r_inj = 10;
        /// Fromm et al. 2022: 0, 0.25, 0.5, 0.75, 1 with r_inj = 10 M)
        public var eps: Double, rInj: Double

        /// false: the flow and the jet sheath (Davelaar et al. 2019: "disk and jet sheath"); true: the jet sheath only (Fromm et al. 2022)
        public var jetOnly: Bool
        public init(eps: Double = 0, rInj: Double = 10, jetOnly: Bool = false) { (self.eps, self.rInj, self.jetOnly) = (eps, rInj, jetOnly) }

        /// (κ, w) for electrons of density n, Θ_e, field B, plasma β at r; nil where they stay thermal (κ outside 3 … 8)
        public func electrons(n: Double, theta: Double, b: Double, beta: Double, r: Double) -> (k: Double, w: Double)? {
            let sigma = b * b / (4 * Double.pi * n * Synchrotron.mp * Comptonization.c * Comptonization.c)
            let k = Kappa.ball(sigma: sigma, beta: beta)
            if !(k > Kappa.kMin && k <= Kappa.kMax) { return nil }

            return (k, Kappa.width(kappa: k, thetaE: theta, sigma: sigma, eps: eps, r: r, rInj: rInj))
        }
    }
}
