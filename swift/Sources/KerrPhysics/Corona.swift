// The corona's X-rays: hot electrons above the inner disc scatter the disc's own ultraviolet photons up to X-ray energies (thermal
// Comptonization). Nothing here is told what spectrum a quasar has. Given the disc (its rings' temperatures, DiscSpectrum.swift) and
// the share of the power its corona takes (Accretion.coronaFraction, from Duras et al. 2020), the corona's energy balance fixes how
// much it amplifies the seed photons, and the Kompaneets equation turns that into a spectrum.
//
// Method
// - Geometry and energy balance: the two-phase disc–corona model (Haardt & Maraschi 1991, ApJ 380, L51; 1993, ApJ 413, 507). A slab
//   corona on each face of the disc, inside R_c, draws a share f of the accretion power from the rings under it; the rest those rings
//   give out themselves as soft "seed" photons, all of which pass through the corona. Of what the corona gives out, half goes back down:
//   a share a (the albedo, 0.15 for a neutral disc and Γ ≈ 2: George & Fabian 1991, MNRAS 249, 352) is reflected, the rest absorbed
//   and given out again as more seed photons (the irradiation feedback). So, with L_cd the power released under the corona,
//       L_out = L_seed + f L,   L_seed = (L_cd − f L) + (1 − a) L_out / 2   ⇒   L_out = 2 L_cd / (1 + a),   A = L_out / L_seed.
//   (f → 1 gives HM91's photon-starved limit A = 2/(1 − a).)
// - R_c: 10 r_g, the size of quasars' X-ray sources from microlensing (Morgan et al. 2012, ApJ 756, 52; Chartas et al. 2016, AN 337,
//   356) and the radius Fabian et al. (2015, MNRAS 451, 4375) take for coronal compactness; the renderer's corona sits at the same height.
//   If the rings inside 10 r_g release less than f L, R_c grows until they release f L.
// - Spectrum: the non-relativistic Kompaneets equation with photon escape, the equation behind nthcomp (Zdziarski, Johnson & Magdziarz
//   1996, MNRAS 283, 193; Życki, Done & Smith 1999, MNRAS 309, 561): photons injected with the seed spectrum diffuse in energy at the
//   electrons' temperature θ = kT_e/m_ec² and leave after τ(1 + τ/3) Thomson times on average. Solved here directly as a steady-state
//   finite-volume problem in ln(hν/kT_e) with Chang & Cooper's (1970, J. Comput. Phys. 6, 1) differencing, so the Wien equilibrium is
//   exact on the grid and photons are conserved to round-off. Its power law has α = Γ − 1 = [9/4 + 1/(θτ(1 + τ/3))]^½ − 3/2 (ZJM96, eq. 2,
//   their interpolation of Sunyaev & Titarchuk 1980).
// - What is assumed and what is derived: kT_e is assumed, 100 keV, a typical value of the measured electron temperatures, which pair
//   production holds near a thermostat line (Fabian et al. 2015; cutoffs E_c ≈ 2–3 kT_e near 200 keV, Ricci et al. 2017, ApJS 233, 17;
//   Ricci et al. 2018, MNRAS 480, 1819). The optical depth τ is derived (the one whose amplification is the energy balance's A), and
//   from it Γ, the cutoff, L(2 keV), L(2–10 keV) and α_ox. Γ depends on kT_e only weakly, through ln(kT_e / kT_seed).
// - Left out: Klein–Nishina and relativistic corrections to the Kompaneets equation (≲ 0.1 in Γ at θ = 0.2, more on the cutoff's shape),
//   the reflected spectrum's shape (its energy, a L_out/2, is reported and added to the outward total but not drawn as a Compton hump),
//   light bending and redshifts near the hole, and the soft excess's warm corona.
import Foundation

public enum Corona {
    /// m_e c², keV
    public static let electronRest = 510.999
    static let keV = 1.602176634e-9   // erg

    /// The electrons' temperature, keV (assumed: see above)
    public static let assumedKTe = 100.0

    /// The disc's albedo to the corona's X-rays (George & Fabian 1991)
    public static let albedo = 0.15

    /// The corona's least radius, r_g (microlensing: Morgan et al. 2012; Chartas et al. 2016)
    public static let size = 10.0

    /// Photon index of thermally Comptonized emission, Γ = [9/4 + 1/(θτ(1 + τ/3))]^½ − ½ (Zdziarski, Johnson & Magdziarz 1996)
    public static func photonIndex(tau: Double, theta: Double) -> Double {
        (2.25 + 1 / (theta * tau * (1 + tau / 3))).squareRoot() - 0.5
    }

    /// The Compton y of the same escape time: y = 4θ τ(1 + τ/3). Γ − 1 = −3/2 + (9/4 + 4/y)^½ (Rybicki & Lightman 1979, eq. 7.76)
    public static func comptonY(tau: Double, theta: Double) -> Double { 4 * theta * tau * (1 + tau / 3) }

    /// The steady Kompaneets equation with escape, ∂n/∂t = θ x⁻² ∂ₓ[x⁴(∂ₓn + n)] − n/T + s = 0 (time in Thomson times, x = hν/kT_e,
    /// T = τ(1 + τ/3)), on cells uniform in ln x. Input and output are photons per cell per unit time.
    public struct Kompaneets {
        public let x: [Double]
        public let du: Double

        public init(xMin: Double = 1e-8, xMax: Double = 40, cells: Int = 640) {
            du = log(xMax / xMin) / Double(cells)
            x = (0..<cells).map { xMin * exp((Double($0) + 0.5) * log(xMax / xMin) / Double(cells)) }
        }

        /// Photons escaping each cell for the photons `q` injected into each cell.
        public func escape(_ q: [Double], theta: Double, tau: Double) -> [Double] {
            let N = x.count, T = tau * (1 + tau / 3)

            // flux through the face between i and i+1: F = x_f⁴ [(n_{i+1} − n_i)/Δx + (1−δ) n_{i+1} + δ n_i], δ = 1/Δx − 1/(e^Δx − 1)
            // (Chang & Cooper 1970) = A_i n_{i+1} − B_i n_i, B = x_f⁴/(e^Δx − 1), A = B + x_f⁴: zero for n ∝ e^{−x}
            var A = [Double](repeating: 0, count: N), B = A

            for i in 0..<(N - 1) {
                let dx = x[i + 1] - x[i], xf = 0.5 * (x[i] + x[i + 1]), x4 = xf * xf * xf * xf

                B[i] = x4 / expm1(dx)
                A[i] = B[i] + x4
            }

            // θ(F_{i+½} − F_{i−½}) − V_i n_i / T = −q_i, V_i = x_i³ Δu; no flux through the ends
            var lo = [Double](repeating: 0, count: N), di = lo, up = lo, rhs = lo

            for i in 0..<N {
                let V = x[i] * x[i] * x[i] * du
                di[i] = -V / T - theta * B[i] - (i > 0 ? theta * A[i - 1] : 0)
                if i < N - 1 { up[i] = theta * A[i] } else { di[i] += theta * B[i] }   // (B[N−1] = 0)
                if i > 0 { lo[i] = theta * B[i - 1] }

                rhs[i] = -q[i]
            }

            // Thomas algorithm (the matrix is column diagonally dominant)
            for i in 1..<N {
                let w = lo[i] / di[i - 1]

                di[i] -= w * up[i - 1]
                rhs[i] -= w * rhs[i - 1]
            }

            var n = [Double](repeating: 0, count: N)
            n[N - 1] = rhs[N - 1] / di[N - 1]
            for i in stride(from: N - 2, through: 0, by: -1) { n[i] = (rhs[i] - up[i] * n[i + 1]) / di[i] }

            return (0..<N).map { max(n[$0], 0) * x[$0] * x[$0] * x[$0] * du / T }
        }

        /// Energy out over energy in
        public func amplification(_ q: [Double], theta: Double, tau: Double) -> Double {
            let e = escape(q, theta: theta, tau: tau)
            return zip(e, x).reduce(0) { $0 + $1.0 * $1.1 } / zip(q, x).reduce(0) { $0 + $1.0 * $1.1 }
        }

        /// The optical depth that amplifies the seed by `gain` (bisection in ln τ; A grows with τ)
        public func depth(for gain: Double, _ q: [Double], theta: Double) -> Double {
            var lo = log(1e-4), hi = log(100.0)
            if amplification(q, theta: theta, tau: exp(lo)) >= gain { return exp(lo) }
            if amplification(q, theta: theta, tau: exp(hi)) <= gain { return exp(hi) }

            // (the Illinois variant of regula falsi on ln A − ln gain, which A's smoothness in ln τ makes converge in ~10 solves; the
            // bisection it replaced took 60, each a Kompaneets solve)
            let g = log(gain)
            var fl = log(amplification(q, theta: theta, tau: exp(lo))) - g, fh = log(amplification(q, theta: theta, tau: exp(hi))) - g, side = 0

            for _ in 0..<100 {
                let m = (lo * fh - hi * fl) / (fh - fl), fm = log(amplification(q, theta: theta, tau: exp(m))) - g
                if abs(fm) < 1e-13 || hi - lo < 1e-13 { return exp(m) }

                if fm < 0 {
                    lo = m
                    fl = fm
                    if side == -1 { fh *= 0.5 }

                    side = -1
                } else {
                    hi = m
                    fh = fm
                    if side == 1 { fl *= 0.5 }

                    side = 1
                }
            }

            return exp(0.5 * (lo + hi))
        }
    }

    /// A quasar's spectrum, outer disc plus corona, as luminosities averaged over directions
    public struct SED {
        public let kTe: Double, tau: Double, theta: Double
        public let gamma: Double            // photon index measured on the spectrum, 2–10 keV
        public let gammaAnalytic: Double    // ZJM96's for this τ, θ
        public let y: Double                // Compton y, 4θτ(1 + τ/3)
        public let fraction: Double         // f, the corona's share of the power (Duras et al. 2020 via Accretion.coronaFraction)
        public let amplification: Double    // A = L_out / L_seed
        public let radius: Double           // R_c, r_g
        public let eddington: Double        // L/L_Edd
        public let lDisc: Double            // erg/s, all the rings (flat-space areas, as DiscSpectrum)
        public let lSeed: Double, lOut: Double, lReflected: Double
        public let l2keV: Double            // L_ν at 2 keV, erg/s/Hz
        public let l2500: Double            // L_ν at 2500 Å
        public let alphaOx: Double          // 0.3838 log(L_2keV / L_2500) (Tananbaum et al. 1979)
        public let l2to10: Double           // erg/s
        public let eCut: Double             // keV: where the spectrum falls to 1/e of its 2–10 keV power law

        // the parts the spectrum is made of
        let outer: [(t: Double, w: Double)]   // outer rings: temperature, 2 faces × 2πR dR
        let grid: Kompaneets
        let out: [Double]                     // photons/s per cell leaving the corona (both directions)

        /// L_ν, erg s⁻¹ Hz⁻¹, outward: the disc beyond the corona, and the half of the corona's light that goes out
        public func lnu(_ nu: Double) -> Double {
            var L = 0.0

            for r in outer {
                let x = Accretion.hP * nu / (Accretion.kB * r.t)
                if x < 100 { L += .pi * 2 * Accretion.hP * nu * nu * nu / (Accretion.c * Accretion.c) / expm1(x) * r.w }
            }

            let u = log(Accretion.hP * nu / (kTe * Corona.keV)), u0 = log(grid.x[0]), k = (u - u0) / grid.du

            if k >= 0 && k <= Double(grid.x.count - 1) {
                let i = min(Int(k), grid.x.count - 2), t = k - Double(i)
                let a = out[i], b = out[i + 1]
                let v = a > 0 && b > 0 ? exp((1 - t) * log(a) + t * log(b)) : (1 - t) * a + t * b

                L += 0.5 * Accretion.hP * v / grid.du   // dN/d ln ν · h
            }

            return L
        }
    }

    static func ringLnu(_ nu: Double, _ rings: [(t: Double, w: Double)]) -> Double {
        var L = 0.0

        for r in rings {
            let x = Accretion.hP * nu / (Accretion.kB * r.t)
            if x < 100 { L += .pi * 2 * Accretion.hP * nu * nu * nu / (Accretion.c * Accretion.c) / expm1(x) * r.w }
        }

        return L
    }

    /// The quasar's spectrum for `supply` M☉/yr onto a hole of `mSun`, spin `a`. nil when there is no thin disc reaching inside the
    /// corona (a hot flow's own Comptonization isn't modelled here).
    public static func sed(supply: Double, mSun m: Double, a: Double, q: Double = 0, j: Double = 0, kTe: Double = assumedKTe,
                           size rMin: Double = size, albedo alb: Double = albedo, lamp: (h: Double, rs: Double)? = nil, bending: Bool = true) -> SED? {
        let s = Accretion.state(supply: supply, mSun: m, a: a, q: q, j: j)
        guard s.thinDisc, s.truncation < rMin, supply > 0 else { return nil }

        let G = Accretion.G, c = Accretion.c, rg = G * m * Accretion.mSun / (c * c)
        let r0 = s.truncation, r1 = min(Accretion.selfGravityRadius(supply: supply, mSun: m, a: a, q: q), 1e6)
        let n = 600, dl = log(r1 / r0) / Double(n)
        var rings = [(r: Double, t: Double, w: Double, l: Double)]()
        let flux = Accretion.surfaceFluxes(s: s, supply: supply, mSun: m, a: a, q: q, j: j)

        for i in 0..<n {
            let r = r0 * exp((Double(i) + 0.5) * dl), F = flux(r)
            guard F > 0 else { continue }

            let R = r * rg, w = 2 * 2 * Double.pi * R * R * dl
            rings.append((r, pow(F / Accretion.sigmaSB, 0.25), w, F * w))
        }

        let L = rings.reduce(0) { $0 + $1.l }
        let f = Accretion.coronaFraction(eddington: s.eddington)

        // R_c: 10 r_g, or out to where the rings under it release f L
        var rc = rMin

        if rings.filter({ $0.r <= rMin }).reduce(0, { $0 + $1.l }) < f * L {
            var cum = 0.0

            for g in rings {
                cum += g.l

                if cum >= f * L {
                    rc = g.r
                    break
                }
            }
        }

        let inner = rings.filter { $0.r <= rc }, outer = rings.filter { $0.r > rc }
        let lcd = inner.reduce(0) { $0 + $1.l }
        let lOut = 2 * lcd / (1 + alb), lSeed = max(lOut - f * L, 1e-9 * lOut), gain = lOut / lSeed

        // the seed: the inner rings' black bodies, every one cooled alike to give out L_seed (their own heat less the corona's share,
        // plus what they absorb of its light)
        let cool = pow(lSeed / lcd, 0.25)
        var seedRings = inner.map { (t: $0.t * cool, w: $0.w) }
        var (lOutU, lSeedU, gainU) = (lOut, lSeed, gain)

        if let lp = lamp {
            // Compact corona instead of a slab: a sphere of radius R_s (r_g) at height h on the axis above each face, as X-ray
            // reverberation lags (h ≈ 3–10 r_g: Fabian et al. 2009, Nature 459, 540; Kara et al. 2016, MNRAS 462, 511) and microlensing
            // sizes (≲ 10 r_g, above) place it. In flat space it intercepts a share R_s² h/d³ dA of a Lambertian disc patch's light
            // (d² = r² + h²), and its downward half irradiates the disc as h/4πd³ (a lamppost: Fukumura & Kazanas 2007; Wilkins &
            // Fabian 2012); of that, (1 − a) is absorbed and given out again, and intercepted again. Per face, with the corona taking
            // f L/2 from the rings inside R_c as above:  L_seed = S₁ + S₂ L_out,  L_out = L_seed + f L/2  ⇒  L_out = (S₁ + f L/2)/(1 − S₂).
            // Light bending, which sends more of the corona's light onto the inner disc, is left out.
            let H = lp.h * rg, Rs = min(lp.rs, lp.h) * rg

            // with `bending`, the corona's light onto the disc is traced along Kerr geodesics (Lamppost): its share per unit area
            // and its energy in the gas's frame, in place of flat space's h/4πd³; what the disc sends back up stays flat-space
            let lpost = bending ? Lamppost(h: lp.h, a: a, q: q, rIn: r0, rOut: min(r1, 1e5)) : nil
            func irr(_ r: Double, _ d3: Double) -> Double { lpost.map { $0.depositPerArea(r) / (rg * rg) } ?? H / (4 * Double.pi * d3) }

            var s1 = 0.0, s2 = 0.0
            let own = rings.map { g -> Double in g.r <= rc ? g.l / g.w * lSeed / lcd : g.l / g.w }   // (each face's own flux, the inner rings less the corona's share)

            for (i, g) in rings.enumerated() {
                let R = g.r * rg, d2 = R * R + H * H, d3 = d2 * d2.squareRoot(), a1 = g.w / 2, cap = Rs * Rs * H / d3

                s1 += own[i] * a1 * cap
                s2 += (1 - alb) * irr(g.r, d3) * a1 * cap
            }
            guard s2 < 1 else { return nil }

            let lo = (s1 + f * L / 2) / (1 - s2), ls = s1 + s2 * lo

            (lOutU, lSeedU, gainU) = (2 * lo, 2 * ls, lo / ls)
            seedRings = rings.enumerated().map { (i, g) in
                let R = g.r * rg, d2 = R * R + H * H, d3 = d2 * d2.squareRoot()
                let fl = own[i] + (1 - alb) * lo * irr(g.r, d3)
                return (t: pow(fl / Accretion.sigmaSB, 0.25), w: g.w * Rs * Rs * H / d3)   // (both faces' coronae: weights over both faces)
            }
        }

        let grid = Kompaneets(), theta = kTe / electronRest
        let qIn = grid.x.map { x -> Double in
            let nu = x * kTe * keV / Accretion.hP
            return ringLnu(nu, seedRings) / Accretion.hP * grid.du   // photons/s in the cell: (L_ν / h) d ln ν
        }

        let tau = grid.depth(for: gainU, qIn, theta: theta)
        var out = grid.escape(qIn, theta: theta, tau: tau)

        // (normalised so it carries exactly L_out: the bisection's last step and the seed's quadrature, each ≲ 10⁻³)
        let eOut = zip(out, grid.x).reduce(0) { $0 + $1.0 * $1.1 } * kTe * keV

        out = out.map { $0 * lOutU / eOut }

        let sed0 = SED(kTe: kTe, tau: tau, theta: theta, gamma: 0, gammaAnalytic: 0, y: 0, fraction: f, amplification: gainU, radius: rc,
                       eddington: s.eddington, lDisc: L, lSeed: lSeedU, lOut: lOutU, lReflected: alb * lOutU / 2, l2keV: 0, l2500: 0, alphaOx: 0,
                       l2to10: 0, eCut: 0, outer: outer.map { (t: $0.t, w: $0.w) }, grid: grid, out: out)
        let nuK = keV / Accretion.hP   // 1 keV in Hz
        let gam = 1 - log(sed0.lnu(10 * nuK) / sed0.lnu(2 * nuK)) / log(5.0)
        let l2 = sed0.lnu(2 * nuK), l25 = sed0.lnu(c / 2500e-8)
        var l210 = 0.0

        for i in 0..<200 {
            let nu = 2 * nuK * pow(5, (Double(i) + 0.5) / 200)
            l210 += sed0.lnu(nu) * nu * log(5.0) / 200
        }

        // the cutoff: where L_ν falls to 1/e of the 2–10 keV power law
        var ec = Double.nan, e = 10.0
        let pl = { (E: Double) in sed0.lnu(10 * nuK) * pow(E / 10, 1 - gam) }

        while e < 40 * kTe {
            if sed0.lnu(e * nuK) < pl(e) / M_E {
                ec = e
                break
            }

            e *= 1.01
        }

        return SED(kTe: kTe, tau: tau, theta: theta, gamma: gam, gammaAnalytic: photonIndex(tau: tau, theta: theta), y: comptonY(tau: tau, theta: theta),
                   fraction: f, amplification: gainU, radius: rc, eddington: s.eddington, lDisc: L, lSeed: lSeedU, lOut: lOutU, lReflected: alb * lOutU / 2,
                   l2keV: l2, l2500: l25, alphaOx: 0.3838 * log10(l2 / l25), l2to10: l210, eCut: ec,
                   outer: sed0.outer, grid: grid, out: out)
    }
}
