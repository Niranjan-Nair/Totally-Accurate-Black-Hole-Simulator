// Ported from ../src/kerr.rs, generalised from Kerr to Kerr–Newman (charge q; q = 0 is the Rust code).
import Foundation

/// Kerr–Newman spacetime in Cartesian Kerr–Schild coordinates, geometric units G = c = M = 1
/// (and Gaussian units for the charge, so q = Q/M).
///
/// The metric is g = η + f l⊗l with
///   f   = (2 r − q²) r² / (r⁴ + a² z²)          (Kerr: q = 0, f = 2 r³ / (r⁴ + a² z²))
///   l   = (1, (r x + a y)/(r²+a²), (r y − a x)/(r²+a²), z/r)
///   r⁴ − (x²+y²+z² − a²) r² − a² z² = 0
/// (Kerr 1963; Kerr & Schild 1965; Newman et al. 1965; Visser 2007, arXiv:0706.0622;
/// Debever, Kamran & McLenaghan 1984 for the Kerr–Schild form of Kerr–Newman).
/// Boyer–Lindquist Δ = r² − 2r + a² + q². Only the metric is modelled: geodesics are those
/// of neutral particles and photons (no Lorentz force).
///
/// Rendering traces photons *backwards* from the camera. A backwards photon that
/// ends in the hole is, in forward time, leaving the past horizon, where the usual
/// ingoing Kerr–Schild chart is singular. We therefore work throughout in the
/// time-reversed chart T = −t. Under t → −t the Kerr(–Newman) solution of spin a becomes
/// the solution of spin −a (the charge only flips the sign of its vector potential, which
/// the metric does not see), so in (T, x, y, z) the metric is the standard ingoing form
/// above with spin `-a`, and camera rays are ordinary future-directed geodesics that
/// cross the horizon smoothly. Every function taking `a` below is the plain ingoing
/// form; callers pass `-a_physical` when they are in the T chart.
///
/// Spin is signed throughout: a < 0 is a hole turning against the disk (whose gas always
/// orbits in the +φ sense). Preconditions: a² + q² ≤ 1.
///
/// Orbit formulae: Bardeen, Press & Teukolsky 1972 (ApJ 178, 347); for Kerr–Newman,
/// Dadhich & Kale 1977 (J. Math. Phys. 18, 1727) and Pugliese, Quevedo & Ruffini 2013
/// (PRD 88, 024042).
/// Disk flux: Novikov & Thorne 1973; Page & Thorne 1974 (ApJ 191, 499) eq. 15n.
public enum Kerr {
    public typealias V3 = SIMD3<Double>
    public typealias V4 = SIMD4<Double>

    /// A 4 × 4 matrix of Doubles, indexed `g[m][n]`.
    public struct M4: Sendable {
        public var r0, r1, r2, r3: V4
        public init(_ r0: V4 = .zero, _ r1: V4 = .zero, _ r2: V4 = .zero, _ r3: V4 = .zero) {
            (self.r0, self.r1, self.r2, self.r3) = (r0, r1, r2, r3)
        }
        public subscript(m: Int) -> V4 {
            get {
                switch m {
                case 0: return r0
                case 1: return r1
                case 2: return r2
                default: return r3
                }
            }
            set {
                switch m {
                case 0: r0 = newValue
                case 1: r1 = newValue
                case 2: r2 = newValue
                default: r3 = newValue
                }
            }
        }
    }

    /// Christoffel symbols Γ^μ_αβ, indexed `g[mu, al, be]`.
    public struct Gamma: Sendable {
        public var c = [Double](repeating: 0, count: 64)
        public init() {}
        public subscript(mu: Int, al: Int, be: Int) -> Double {
            get { c[16 * mu + 4 * al + be] }
            set { c[16 * mu + 4 * al + be] = newValue }
        }
    }

    // MARK: - Geometry and horizons

    /// Kerr–Schild radial coordinate (equals the Boyer–Lindquist r). Pure coordinate
    /// geometry: the same for Kerr–Newman, so it takes no charge.
    public static func ksR(_ x: V3, a: Double) -> Double {
        let a2 = a * a
        let b = x.x * x.x + x.y * x.y + x.z * x.z - a2
        return (0.5 * (b + (b * b + 4.0 * a2 * x.z * x.z).squareRoot())).squareRoot()
    }

    /// Cartesian position of the point with Kerr–Schild radius r and polar angle θ
    /// (on the −y side): x + i y = (r − i a) e^{iφ} sin θ, z = r cos θ. Coordinate geometry
    /// only (no charge).
    public static func position(r: Double, theta: Double, a: Double) -> V3 {
        V3(0.0, -(r * r + a * a).squareRoot() * sin(theta), r * cos(theta))
    }

    /// √(1 − a² − q²), with roundoff below zero at extremality taken as zero.
    @inline(__always) static func horizonRoot(_ a: Double, _ q: Double) -> Double {
        let d = 1.0 - a * a - q * q
        return (d < 0 && d > -1e-12 ? 0.0 : d).squareRoot()
    }

    /// Outer (event) horizon, r₊ = 1 + √(1 − a² − q²).
    public static func horizon(a: Double, q: Double = 0) -> Double {
        1.0 + horizonRoot(a, q)
    }

    /// Inner (Cauchy) horizon, r₋ = 1 − √(1 − a² − q²).
    public static func innerHorizon(a: Double, q: Double = 0) -> Double {
        1.0 - horizonRoot(a, q)
    }

    /// Surface gravities of the outer and inner horizons, κ± = (r± − r∓) / 2(r±² + a²), in
    /// units of 1/M (κ₋ as a magnitude); the same form holds for Kerr–Newman. κ₊ sets the
    /// Hawking temperature; κ₋ the rate at which infalling light piles up, blueshifted, at
    /// the inner horizon. Both vanish for an extremal hole (a² + q² = 1).
    public static func surfaceGravity(a: Double, q: Double = 0) -> (outer: Double, inner: Double) {
        let (rp, rm) = (horizon(a: a, q: q), innerHorizon(a: a, q: q))
        return ((rp - rm) / (2.0 * (rp * rp + a * a)), (rp - rm) / (2.0 * (rm * rm + a * a)))
    }

    /// Angular velocity of the horizon, Ω_H = a / (r₊² + a²), in 1/M.
    public static func horizonOmega(a: Double, q: Double = 0) -> Double {
        let rp = horizon(a: a, q: q)
        return a / (rp * rp + a * a)
    }

    /// Area of the horizon, 4π(r₊² + a²), in M².
    public static func horizonArea(a: Double, q: Double = 0) -> Double {
        let rp = horizon(a: a, q: q)
        return 4.0 * Double.pi * (rp * rp + a * a)
    }

    /// Electrostatic potential of the horizon (Kerr–Newman), Φ_H = q r₊ / (r₊² + a²).
    /// With it the Smarr formula reads M = 2Ω_H J + κA/4π + Φ_H Q (Smarr 1973).
    public static func horizonPotential(a: Double, q: Double = 0) -> Double {
        let rp = horizon(a: a, q: q)
        return q * rp / (rp * rp + a * a)
    }

    /// Hawking temperature in kelvin of a hole of `massSolar` suns: T = ħκ / 2πc k_B,
    /// with κ₊ in physical units c⁴/(GM) × κ̂. (q is the dimensionless charge Q/M.)
    public static func hawkingKelvin(a: Double, q: Double = 0, massSolar: Double) -> Double {
        let hbar = 1.054_571_817e-34
        let c = 2.997_924_58e8
        let g = 6.674_30e-11
        let kb = 1.380_649e-23
        let msun = 1.988_92e30
        return hbar * c * c * c * surfaceGravity(a: a, q: q).outer / (2.0 * Double.pi * kb * g * msun * massSolar)
    }

    // MARK: - Orbits

    /// Innermost stable circular orbit of a disk turning in the +φ sense. Spin is signed:
    /// a < 0 is a hole turning against the disk, whose ISCO moves out to 9 M at a = −1.
    ///
    /// Kerr (q = 0): the closed form of BPT 1972 eq. 2.21. Kerr–Newman: the largest root
    /// of the marginal-stability condition dE/dr = 0,
    ///   r(6r − r² − 9q² + 3a²) + 4q²(q² − a²) − 8a (r − q²)^{3/2} = 0
    /// (e.g. Pugliese et al. 2013), by bisection above the +φ photon orbit. At a = 0 this
    /// is the Reissner–Nordström r³ − 6r² + 9q²r − 4q⁴ = 0.
    public static func isco(a: Double, q: Double = 0) -> Double {
        if q == 0 {
            let z1 = 1.0 + cbrt(1.0 - a * a) * (cbrt(1.0 + a) + cbrt(1.0 - a))
            let z2 = (3.0 * a * a + z1 * z1).squareRoot()
            let sgn: Double = a.sign == .minus ? -1.0 : 1.0
            return 3.0 + z2 - sgn * ((3.0 - z1) * (3.0 + z1 + 2.0 * z2)).squareRoot()
        }
        let q2 = q * q
        func h(_ r: Double) -> Double {
            let s = max(r - q2, 0.0)
            return r * (6.0 * r - r * r - 9.0 * q2 + 3.0 * a * a) + 4.0 * q2 * (q2 - a * a) - 8.0 * a * s * s.squareRoot()
        }
        var lo = photonOrbit(a: a, q: q, prograde: true)
        var hi = 10.0
        for _ in 0..<200 {
            let m = 0.5 * (lo + hi)
            if m == lo || m == hi { break }
            if h(m) > 0 { lo = m } else { hi = m }
        }
        return 0.5 * (lo + hi)
    }

    /// Equatorial circular photon orbit. `prograde` is the orbit turning in the +φ sense
    /// with the (signed) spin a, as in the Rust.
    ///
    /// Kerr (q = 0): BPT 1972 eq. 2.18. Kerr–Newman: the largest root of
    ///   r² − 3r + 2q² ± 2a√(r − q²) = 0   (+ prograde, − retrograde),
    /// where the circular-orbit energy diverges, by bisection between r₊ and 4.5 (the
    /// left side is ≤ 0 at r₊ and > 0 at 4.5 for every a² + q² ≤ 1). At a = 0 this is the
    /// Reissner–Nordström photon sphere (3 + √(9 − 8q²))/2.
    public static func photonOrbit(a: Double, q: Double = 0, prograde: Bool) -> Double {
        if q == 0 {
            let s = prograde ? -a : a
            return 2.0 * (1.0 + cos((2.0 / 3.0) * acos(s)))
        }
        let (q2, sa) = (q * q, prograde ? a : -a)
        func f(_ r: Double) -> Double { r * r - 3.0 * r + 2.0 * q2 + 2.0 * sa * max(r - q2, 0.0).squareRoot() }
        var lo = horizon(a: a, q: q)
        var hi = 4.5
        for _ in 0..<200 {
            let m = 0.5 * (lo + hi)
            if m == lo || m == hi { break }
            if f(m) > 0 { hi = m } else { lo = m }
        }
        return 0.5 * (lo + hi)
    }

    /// Radius inside which a backwards ray heading inwards is taken as captured: no
    /// null geodesic has a radial turning point between the horizon and the prograde
    /// equatorial photon orbit. Just inside that orbit, but never at or below the
    /// horizon (at a ≳ 0.9955, 0.985 r_ph would fall inside r_h).
    public static func captureRadius(a: Double, q: Double = 0) -> Double {
        let (rh, rph) = (horizon(a: a, q: q), photonOrbit(a: abs(a), q: q, prograde: true))
        return max(0.985 * rph, rh + 0.5 * (rph - rh))
    }

    /// Bardeen's critical curve (1973): the edge of the shadow on the sky of a distant
    /// observer at inclination `thetaO` from the spin axis, as `n` points (α, β) in units
    /// of M, α perpendicular to the projected spin axis and β along it. Each point comes
    /// from a spherical photon orbit of radius r between the prograde and retrograde
    /// equatorial ones, where the radial potential
    ///   R(r) = [(r² + a²) − aξ]² − Δ[η + (ξ − a)²],  Δ = r² − 2r + a² + q²,
    /// has a double root, with constants of motion
    ///   ξ = L_z/E = (r²(3 − r) − a²(r + 1) − 2q² r) / (a(r − 1)),
    ///   η = Q/E² = r²(4a²(r − q²) − (r² − 3r + 2q²)²) / (a²(r − 1)²),
    /// (Kerr: q = 0, η = r³(4a² − r(r − 3)²) / (a²(r − 1)²)), and
    /// α = −ξ / sin θ_o, β = ±√(η + a² cos² θ_o − ξ² cot² θ_o).
    /// For |a| < 1e-6 the curve is the circle of radius b_c = r_ph²/√Δ(r_ph) at the
    /// photon sphere (3√3 for Schwarzschild).
    public static func criticalCurve(a: Double, q: Double = 0, thetaO: Double, n: Int) -> [SIMD2<Double>] {
        let (st, ct) = (sin(thetaO), cos(thetaO))
        let q2 = q * q
        if abs(a) < 1e-6 {
            let rph = photonOrbit(a: 0.0, q: q, prograde: true)
            let b = q == 0 ? 27.0.squareRoot() : rph * rph / (rph * rph - 2.0 * rph + q2).squareRoot()
            return (0..<n).map { i in
                let t = 2.0 * Double.pi * Double(i) / Double(n)
                return SIMD2(b * cos(t), b * sin(t))
            }
        }
        func xi(_ r: Double) -> Double { (r * r * (3.0 - r) - a * a * (r + 1.0) - 2.0 * q2 * r) / (a * (r - 1.0)) }
        func eta(_ r: Double) -> Double {
            let p = r * r - 3.0 * r + 2.0 * q2
            return r * r * (4.0 * a * a * (r - q2) - p * p) / (a * a * (r - 1.0) * (r - 1.0))
        }
        func beta2(_ r: Double) -> Double { let x = xi(r); return eta(r) + a * a * ct * ct - x * x * ct * ct / (st * st) }
        // Visible orbits: those with β² ≥ 0; find that range of r by bisection from the
        // middle of the photon shell, where β² is largest.
        let (r1, r2) = (photonOrbit(a: abs(a), q: q, prograde: true), photonOrbit(a: abs(a), q: q, prograde: false))
        let mid = 0.5 * (r1 + r2)
        func edge(_ lo0: Double, _ hi0: Double) -> Double {
            // lo has β² ≥ 0, hi may not
            var (lo, hi) = (lo0, hi0)
            if beta2(hi) >= 0.0 { return hi }
            for _ in 0..<100 {
                let m = 0.5 * (lo + hi)
                if beta2(m) >= 0.0 { lo = m } else { hi = m }
            }
            return lo
        }
        let (ra, rb) = (edge(mid, r1), edge(mid, r2))
        let half = n / 2
        var out: [SIMD2<Double>] = []
        out.reserveCapacity(2 * half)
        for sign in [1.0, -1.0] {
            for i in 0..<half {
                // Cosine spacing crowds points towards the ends, where β changes fastest.
                var u = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(max(half - 1, 1)))
                if sign < 0 { u = 1.0 - u }
                let r = ra + (rb - ra) * u
                out.append(SIMD2(-xi(r) / st, sign * max(beta2(r), 0.0).squareRoot()))
            }
        }
        return out
    }

    /// Angular velocity of the circular equatorial geodesic turning in the +φ sense
    /// (prograde for a > 0): Ω = √(r − q²) / (r² + a√(r − q²)) (Kerr: 1/(r^{3/2} + a)).
    public static func keplerOmega(_ r: Double, a: Double, q: Double = 0) -> Double {
        let s = (r - q * q).squareRoot()
        return s / (r * r + a * s)
    }

    /// Specific energy and angular momentum of the +φ circular orbit at r (BPT 1972
    /// eq. 2.12–2.13; Kerr–Newman: Dadhich & Kale 1977), with s = √(r − q²):
    ///   E = (r² − 2r + q² + a s) / (r √(r² − 3r + 2q² + 2a s)),
    ///   L = (s(r² + a²) − a(2r − q²)) / (r √(r² − 3r + 2q² + 2a s)).
    public static func circularEL(_ r: Double, a: Double, q: Double = 0) -> (e: Double, l: Double) {
        let q2 = q * q
        let r2 = r * r
        let s = (r - q2).squareRoot()
        let d = (1.0 - 3.0 / r + (2.0 * q2 + 2.0 * a * s) / r2).squareRoot()
        return ((1.0 - 2.0 / r + (q2 + a * s) / r2) / d,
                (s * (1.0 + a * a / r2) - a * (2.0 * r - q2) / r2) / d)
    }

    /// Angular velocity of the +φ circular orbit and its radial derivative,
    /// dΩ/dr = r(4q² − 3r) / (2s (r² + a s)²), s = √(r − q²).
    public static func circularOmega(_ r: Double, a: Double, q: Double = 0) -> (omega: Double, dOmega: Double) {
        let q2 = q * q
        let s = (r - q2).squareRoot()
        let d = r * r + a * s
        return (s / d, r * (4.0 * q2 - 3.0 * r) / (2.0 * s * d * d))
    }

    // MARK: - Metric

    /// f, l_i and r of the Kerr–Schild form: f = (2r − q²) r² / (r⁴ + a² z²).
    public static func ksFL(_ x: V3, a: Double, q: Double = 0) -> (f: Double, l: V3, r: Double) {
        let r = ksR(x, a: a)
        let r2 = r * r
        let a2 = a * a
        let f = (2.0 * r - q * q) * r2 / (r2 * r2 + a2 * x.z * x.z)
        let l = V3((r * x.x + a * x.y) / (r2 + a2), (r * x.y - a * x.x) / (r2 + a2), x.z / r)
        return (f, l, r)
    }

    public static func metric(_ x: V3, a: Double, q: Double = 0) -> M4 {
        metricS(x, a: a, q: q, sig: 1.0)
    }

    /// Kerr–Schild metric g = η + f l⊗l with l = (sig, l_i(a)). In the reversed time T
    /// used for tracing, `sig = 1, a = −spin` is the chart that is regular on the past
    /// horizon (everything outside the hole), and `sig = −1, a = +spin` is the chart
    /// regular on the future horizon, which also covers the inside of the hole.
    public static func metricS(_ x: V3, a: Double, q: Double = 0, sig: Double) -> M4 {
        let (f, l, _) = ksFL(x, a: a, q: q)
        let l4 = V4(sig, l.x, l.y, l.z)
        var g = M4(f * l4[0] * l4, f * l4[1] * l4, f * l4[2] * l4, f * l4[3] * l4)
        g.r0[0] -= 1.0
        g.r1[1] += 1.0
        g.r2[2] += 1.0
        g.r3[3] += 1.0
        return g
    }

    public static func dot(_ g: M4, _ u: V4, _ v: V4) -> Double {
        var s = 0.0
        for m in 0..<4 {
            for n in 0..<4 {
                s += g[m][n] * u[m] * v[n]
            }
        }
        return s
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Orthonormal frame of the reference ("hovering") observer at `x`.
    public struct Frame: Sendable {
        /// Timelike leg, future-directed in the T chart. The physical 4-velocity is `-u`.
        public var u: V4
        /// Spatial legs (three), close to the coordinate x, y, z axes far from the hole.
        public var e: [V4]
        /// Physical angular velocity dφ/dt the observer is forced to have (0 when it can hover).
        public var omega: Double
        public init(u: V4, e: [V4], omega: Double) { (self.u, self.e, self.omega) = (u, e, omega) }
    }

    /// The observer the camera is attached to when it has no velocity of its own.
    ///
    /// Far from the hole this is the static observer u ∝ ∂_t, who feels no pull because
    /// their thrust cancels gravity exactly. Static observers stop existing at the
    /// ergosurface (∂_t turns spacelike, where (2r − q²)/Σ = 1), so approaching it the
    /// observer is blended into the zero-angular-momentum observer u ∝ ∂_t + ω ∂_φ
    /// (Bardeen 1970), ω = a(2r − q²) / ((r² + a²)² − Δa² sin²θ), which exists everywhere
    /// outside the horizon. `a` is the physical spin.
    public static func referenceFrame(_ x: V3, a: Double, q: Double = 0) -> Frame {
        let at = -a // T chart
        let g = metric(x, a: at, q: q)
        let r = ksR(x, a: at)
        let r2 = r * r
        let a2 = a * a
        let q2 = q * q
        let cos2 = min((x.z / r) * (x.z / r), 1.0)
        let sigma = r2 + a2 * cos2
        let delta = r2 - 2.0 * r + a2 + q2
        // Frame-dragging angular velocity of the ZAMO (physical sign, + for a > 0).
        let zamo = a * (2.0 * r - q2) / ((r2 + a2) * (r2 + a2) - delta * a2 * (1.0 - cos2))
        // g_tt = −(1 − (2r − q²)/Σ): static observers exist only outside the ergosurface
        // ((2r − q²)/Σ = 1). Hover as a static observer until close to it, then blend into
        // the zero-angular-momentum frame before ∂_t goes null.
        let s = smoothstep(0.8, 0.97, (2.0 * r - q2) / sigma)
        let omega = s * zamo
        // ∂_T + Ω̃ ∂_φ with Ω̃ = −ω, ∂_φ = (0, −y, x, 0).
        var u = V4(1.0, omega * x.y, -omega * x.x, 0.0)
        u *= 1.0 / (-dot(g, u, u)).squareRoot()
        var e: [V4] = []
        for i in 0..<3 {
            var v = V4.zero
            v[i + 1] = 1.0
            v += dot(g, v, u) * u
            for prev in e {
                v -= dot(g, v, prev) * prev
            }
            e.append(v * (1.0 / dot(g, v, v).squareRoot()))
        }
        return Frame(u: u, e: e, omega: omega)
    }

    // MARK: - Geodesics

    /// Hamilton's equations for H = ½ g^{μν} p_μ p_ν in Kerr–Schild form (neutral
    /// particles and photons). Returns (dx/dλ, dp/dλ, dT/dλ). `pt` is the conserved
    /// covariant time component. The fragment shader carries a line-for-line copy of
    /// this function (the Rust/Kerr one; with charge, f and ∇f change as below).
    public static func geodesicRHS(_ x: V3, _ p: V3, pt: Double, a: Double, q: Double = 0) -> (dx: V3, dp: V3, dt: Double) {
        geodesicRHSS(x, p, pt: pt, a: a, q: q, sig: 1.0)
    }

    /// The same for the chart with l = (sig, l_i(a)); see `metricS`.
    /// With N = (2r − q²) r² and S = r⁴ + a² z², f = N/S and
    /// ∇f = [(6r² − 2q² r) − 4r³ f] / S ∇r − 2a² z f / S ẑ.
    public static func geodesicRHSS(_ x: V3, _ p: V3, pt: Double, a: Double, q: Double = 0, sig: Double) -> (dx: V3, dp: V3, dt: Double) {
        let a2 = a * a
        let q2 = q * q
        let b = x.x * x.x + x.y * x.y + x.z * x.z - a2
        let r2 = 0.5 * (b + (b * b + 4.0 * a2 * x.z * x.z).squareRoot())
        let r = r2.squareRoot()
        let ra = r2 + a2
        let invRa = 1.0 / ra
        let invS = 1.0 / (r2 * r2 + a2 * x.z * x.z)
        let f = (2.0 * r - q2) * r2 * invS
        let l = V3((r * x.x + a * x.y) * invRa, (r * x.y - a * x.x) * invRa, x.z / r)
        let pl = -sig * pt + l.x * p.x + l.y * p.y + l.z * p.z
        let dx = p - f * pl * l
        let dt = -pt + sig * f * pl
        // ∇r
        let gr = V3(r2 * r * x.x * invS, r2 * r * x.y * invS, r * x.z * ra * invS)
        // ∇f
        let k = (6.0 * r2 - 2.0 * q2 * r - 4.0 * r2 * r * f) * invS
        let gf = V3(k * gr.x, k * gr.y, k * gr.z - 2.0 * a2 * x.z * f * invS)
        // (∂_i l_j) p_j
        let c = (x.x * p.x + x.y * p.y) * invRa - 2.0 * r * (l.x * p.x + l.y * p.y) * invRa - x.z * p.z / r2
        let dlp = V3(c * gr.x + (r * p.x - a * p.y) * invRa,
                     c * gr.y + (a * p.x + r * p.y) * invRa,
                     c * gr.z + p.z / r)
        let dp = 0.5 * pl * pl * gf + f * pl * dlp
        return (dx, dp, dt)
    }

    public static func hamiltonian(_ x: V3, _ p: V3, pt: Double, a: Double, q: Double = 0) -> Double {
        let (f, l, _) = ksFL(x, a: a, q: q)
        let pl = -pt + l.x * p.x + l.y * p.y + l.z * p.z
        return 0.5 * (-pt * pt + p.x * p.x + p.y * p.y + p.z * p.z - f * pl * pl)
    }

    /// Lower the index of a contravariant vector k^μ at x: returns (p_T, p_i).
    public static func lower(_ x: V3, _ k: V4, a: Double, q: Double = 0) -> (pt: Double, p: V3) {
        lowerS(x, k, a: a, q: q, sig: 1.0)
    }

    public static func lowerS(_ x: V3, _ k: V4, a: Double, q: Double = 0, sig: Double) -> (pt: Double, p: V3) {
        let (f, l, _) = ksFL(x, a: a, q: q)
        let lk = sig * k[0] + l.x * k[1] + l.y * k[2] + l.z * k[3]
        return (-k[0] + sig * f * lk, V3(k[1], k[2], k[3]) + f * lk * l)
    }

    // MARK: - Disk

    /// Peak effective temperature (kelvin) of a Novikov–Thorne disk around a hole of
    /// `mSun` solar masses, spin `a` and charge `q`, accreting at `mdotEdd` times the Eddington
    /// rate (Ṁ = mdotEdd · L_Edd / (η c²), η = 1 − E_isco + Ω_isco j L_isco), with
    /// an inner-edge torque `j` (see torqueFlux; 0 for Novikov–Thorne).
    ///
    /// F = F̃ · Ṁ c⁶ / (G M)² with F̃ from `diskFlux`, T = (F / σ_SB)^{1/4}.
    /// With L_Edd = 1.2572e31 W and G M_sun / c² = 1476.6 m this is
    /// T = (F̃_peak · mdotEdd / (η · mSun) · 1.0169e32)^{1/4}.
    /// (The Rust evaluated E and L at `a.max(1e-9)`, which for a retrograde disk took them
    /// from the wrong orbit; here η is `efficiency(a:q:j:)`, identical for a ≥ 0.)
    public static func diskPeakTemperature(a: Double, q: Double = 0, mSun: Double, mdotEdd: Double, j: Double) -> Double {
        let rIn = isco(a: a, q: q)
        // Efficiency, including the work done by an inner-edge torque.
        let eta = efficiency(a: a, q: q, j: j)
        var peak = 0.0
        var r = rIn
        while r < 40.0 * rIn {
            peak = max(peak, diskFlux(r, a: a, q: q, j: j))
            r *= 1.002
        }
        return pow(peak * mdotEdd / (eta * mSun) * 1.0169e32, 0.25)
    }

    /// Spin clamped short of extremality for the disk formulae: |a| ≤ 0.99999 √(1 − q²).
    @inline(__always) static func clampSpin(_ a: Double, _ q: Double) -> Double {
        let amax = q == 0 ? 0.99999 : 0.99999 * max(1.0 - q * q, 0.0).squareRoot()
        return min(max(a, -amax), amax)
    }

    private static let gl16 = Elliptic.gaussLegendre(16)

    /// ∫_{r_isco}^{r} (E − ΩL) dL/dr dr for the +φ circular orbits, integrated by parts with
    /// dE = Ω dL into [(E − ΩL) L] + ∫ Ω,r L² dr, the last by Gauss–Legendre in w = r^{−1/2}
    /// (where its integrand is nearly constant), panels graded towards the ISCO.
    static func noviThorneIntegral(_ r: Double, ri: Double, a: Double, q: Double) -> Double {
        let (e, l) = circularEL(r, a: a, q: q)
        let om = keplerOmega(r, a: a, q: q)
        let (ei, li) = circularEL(ri, a: a, q: q)
        let oi = keplerOmega(ri, a: a, q: q)
        let (wi, wr) = (1.0 / ri.squareRoot(), 1.0 / r.squareRoot())
        let panels = 8
        var integral = 0.0
        for k in 0..<panels {
            let (t0, t1) = (Double(k) / Double(panels), Double(k + 1) / Double(panels))
            let (hi, lo) = (wi - (wi - wr) * t0 * t0, wi - (wi - wr) * t1 * t1)
            for (x, w) in zip(gl16.nodes, gl16.weights) {
                let ww = 0.5 * (hi + lo) + 0.5 * (hi - lo) * x
                let s = 1.0 / (ww * ww)
                let ls = circularEL(s, a: a, q: q).l
                integral += 0.5 * (hi - lo) * w * circularOmega(s, a: a, q: q).dOmega * ls * ls * 2.0 / (ww * ww * ww)
            }
        }
        return (e - om * l) * l - (ei - oi * li) * li + integral
    }

    /// Time-averaged radiant flux from one face of a Novikov–Thorne disk, in units of
    /// Ṁ / M² (Page & Thorne 1974 eq. 15n). Zero at and inside the ISCO.
    ///
    /// Kerr (q = 0): Page & Thorne's closed form. Kerr–Newman: their general formula
    ///   F = −Ω,r / (4π √−g (E − ΩL)²) ∫_{r_isco}^{r} (E − ΩL) L,r dr,  √−g = r,
    /// with E, L, Ω of the Kerr–Newman circular orbits (see `noviThorneIntegral`).
    public static func pageThorneFlux(_ r: Double, a: Double, q: Double = 0) -> Double {
        // Signed: the same closed form holds for a disk counter-rotating with the hole.
        let a = clampSpin(a, q)
        if q != 0 {
            let ri = isco(a: a, q: q)
            if r <= ri { return 0.0 }
            let (e, l) = circularEL(r, a: a, q: q)
            let (om, dom) = circularOmega(r, a: a, q: q)
            let em = e - om * l
            return -dom / (4.0 * Double.pi * r * em * em) * noviThorneIntegral(r, ri: ri, a: a, q: q)
        }
        let x0 = isco(a: a).squareRoot()
        let x = r.squareRoot()
        if x <= x0 { return 0.0 }
        let th = acos(a) / 3.0
        let pi3 = Double.pi / 3.0
        let x1 = 2.0 * cos(th - pi3)
        let x2 = 2.0 * cos(th + pi3)
        let x3 = -2.0 * cos(th)
        func term(_ xi: Double, _ xj: Double, _ xk: Double) -> Double {
            3.0 * (xi - a) * (xi - a) / (xi * (xi - xj) * (xi - xk)) * log((x - xi) / (x0 - xi))
        }
        let bracket = x - x0 - 1.5 * a * log(x / x0) - term(x1, x2, x3) - term(x2, x1, x3) - term(x3, x1, x2)
        return 3.0 / (8.0 * Double.pi) * bracket / (pow(x, 4) * (x * x * x - 3.0 * x + 2.0 * a))
    }

    // MARK: - Curvature and transport

    /// Inverse of metricS: g^{μν} = η^{μν} − f l^μ l^ν, l^μ = (−sig, l_i).
    public static func inverseS(_ x: V3, a: Double, q: Double = 0, sig: Double) -> M4 {
        let (f, l, _) = ksFL(x, a: a, q: q)
        let l4 = V4(-sig, l.x, l.y, l.z)
        var g = M4(-f * l4[0] * l4, -f * l4[1] * l4, -f * l4[2] * l4, -f * l4[3] * l4)
        g.r0[0] -= 1.0
        g.r1[1] += 1.0
        g.r2[2] += 1.0
        g.r3[3] += 1.0
        return g
    }

    /// Christoffel symbols Γ^μ_αβ of metricS, from central differences of the metric
    /// (which does not depend on time).
    public static func christoffelS(_ x: V3, a: Double, q: Double = 0, sig: Double) -> Gamma {
        let h = 1e-5 * (1.0 + max(abs(x.x), abs(x.y), abs(x.z), 0.0))
        var dg = [M4](repeating: M4(), count: 4) // dg[k][m][n] = ∂_k g_mn
        for k in 1..<4 {
            var (xp, xm) = (x, x)
            xp[k - 1] += h
            xm[k - 1] -= h
            let (gp, gm) = (metricS(xp, a: a, q: q, sig: sig), metricS(xm, a: a, q: q, sig: sig))
            for m in 0..<4 {
                dg[k][m] = (gp[m] - gm[m]) / (2.0 * h)
            }
        }
        let gi = inverseS(x, a: a, q: q, sig: sig)
        var out = Gamma()
        for mu in 0..<4 {
            for al in 0..<4 {
                for be in 0..<4 {
                    var s = 0.0
                    for nu in 0..<4 {
                        s += 0.5 * gi[mu][nu] * (dg[al][nu][be] + dg[be][nu][al] - dg[nu][al][be])
                    }
                    out[mu, al, be] = s
                }
            }
        }
        return out
    }

    /// Parallel transport of `v` along a displacement `dx` (4-vector, coordinate
    /// differences) starting at `x`: dv^μ = −Γ^μ_αβ dx^α v^β, second order (midpoint).
    public static func transportS(_ x: V3, dx: V4, v: V4, a: Double, q: Double = 0, sig: Double) -> V4 {
        var vs = [v]
        transportManyS(x, dx: dx, vs: &vs, a: a, q: q, sig: sig)
        return vs[0]
    }

    /// transportS for several vectors at once, sharing the Christoffel symbols.
    public static func transportManyS(_ x: V3, dx: V4, vs: inout [V4], a: Double, q: Double = 0, sig: Double) {
        func apply(_ g: Gamma, _ v: V4) -> V4 {
            var d = V4.zero
            for mu in 0..<4 {
                var s = 0.0
                for al in 0..<4 {
                    for be in 0..<4 {
                        s += g[mu, al, be] * dx[al] * v[be]
                    }
                }
                d[mu] = -s
            }
            return d
        }
        let g0 = christoffelS(x, a: a, q: q, sig: sig)
        let gm = christoffelS(V3(x.x + 0.5 * dx[1], x.y + 0.5 * dx[2], x.z + 0.5 * dx[3]), a: a, q: q, sig: sig)
        for i in vs.indices {
            let v = vs[i]
            let k1 = apply(g0, v)
            let k2 = apply(gm, v + 0.5 * k1)
            vs[i] = v + k2
        }
    }

    /// Tidal tensor E_ij = R_{iαjβ} u^α u^β in the orthonormal triad `e` (three legs) of an
    /// observer with 4-velocity `u`: the relative acceleration of nearby free particles is
    /// −E_ij ξ^j. Riemann from differences of the Christoffel symbols. (For q ≠ 0 the
    /// spacetime is not vacuum and E includes the Ricci part sourced by the field.)
    public static func tidalTensorS(_ x: V3, u: V4, e: [V4], a: Double, q: Double = 0, sig: Double) -> [[Double]] {
        let h = 1e-4 * (1.0 + max(abs(x.x), abs(x.y), abs(x.z), 0.0))
        let g0 = christoffelS(x, a: a, q: q, sig: sig)
        var dgam = [Gamma](repeating: Gamma(), count: 4) // dgam[k][mu, al, be] = ∂_k Γ^mu_al be
        for k in 1..<4 {
            var (xp, xm) = (x, x)
            xp[k - 1] += h
            xm[k - 1] -= h
            let (gp, gm) = (christoffelS(xp, a: a, q: q, sig: sig), christoffelS(xm, a: a, q: q, sig: sig))
            for i in 0..<64 {
                dgam[k].c[i] = (gp.c[i] - gm.c[i]) / (2.0 * h)
            }
        }
        // R^ρ_σμν = ∂_μ Γ^ρ_νσ − ∂_ν Γ^ρ_μσ + Γ^ρ_μλ Γ^λ_νσ − Γ^ρ_νλ Γ^λ_μσ.
        func riem(_ rho: Int, _ sg: Int, _ mu: Int, _ nu: Int) -> Double {
            var r = dgam[mu][rho, nu, sg] - dgam[nu][rho, mu, sg]
            for l in 0..<4 {
                r += g0[rho, mu, l] * g0[l, nu, sg] - g0[rho, nu, l] * g0[l, mu, sg]
            }
            return r
        }
        // E^ρ_ν = R^ρ_σμν u^σ u^μ, then E_ij = e_i · E e_j.
        var ev = M4()
        for rho in 0..<4 {
            for nu in 0..<4 {
                var sum = 0.0
                for sg in 0..<4 {
                    for mu in 0..<4 where u[sg] != 0.0 && u[mu] != 0.0 {
                        sum += riem(rho, sg, mu, nu) * u[sg] * u[mu]
                    }
                }
                // R^ρ_σμν u^σ u^μ = −R^ρ_{σ ν μ} u^σ u^μ: the sign of E_ij = R_{iαjβ}u^α u^β.
                ev[rho][nu] = -sum
            }
        }
        let g = metricS(x, a: a, q: q, sig: sig)
        var out = [[Double]](repeating: [0, 0, 0], count: 3)
        for i in 0..<3 {
            for j in 0..<3 {
                var w = V4.zero
                for rho in 0..<4 {
                    w[rho] = (ev[rho] * e[j]).sum()
                }
                out[i][j] = dot(g, e[i], w)
            }
        }
        return out
    }

    /// Eigenvalues of a symmetric 3 × 3 matrix, ascending (trigonometric method).
    public static func sym3Eigenvalues(_ m: [[Double]]) -> V3 {
        let p1 = m[0][1] * m[0][1] + m[0][2] * m[0][2] + m[1][2] * m[1][2]
        let q = (m[0][0] + m[1][1] + m[2][2]) / 3.0
        let p2 = (m[0][0] - q) * (m[0][0] - q) + (m[1][1] - q) * (m[1][1] - q) + (m[2][2] - q) * (m[2][2] - q) + 2.0 * p1
        let p = (p2 / 6.0).squareRoot()
        if p < 1e-300 { return V3(q, q, q) }
        func b(_ i: Int, _ j: Int) -> Double { (m[i][j] - (i == j ? q : 0.0)) / p }
        let det = b(0, 0) * (b(1, 1) * b(2, 2) - b(1, 2) * b(2, 1))
            - b(0, 1) * (b(1, 0) * b(2, 2) - b(1, 2) * b(2, 0))
            + b(0, 2) * (b(1, 0) * b(2, 1) - b(1, 1) * b(2, 0))
        let phi = acos(min(max(det / 2.0, -1.0), 1.0)) / 3.0
        let e1 = q + 2.0 * p * cos(phi)
        let e3 = q + 2.0 * p * cos(phi + 2.0 * Double.pi / 3.0)
        return V3(e3, 3.0 * q - e1 - e3, e1)
    }

    // MARK: - Torque, thickness, plunge

    /// Default inner-edge torque, as a fraction of the angular momentum carried through
    /// the innermost stable orbit. GRMHD thin disks radiate some 5–10% more than
    /// Novikov–Thorne (Noble, Krolik & Hawley 2010; Penna et al. 2010); j = 0.1 adds
    /// about 10–15% here, with the extra light concentrated at the inner edge.
    public static let defaultTorque: Double = 0.1

    /// Extra flux from one face when a torque acts at the innermost stable orbit
    /// (Agol & Krolik 2000): the stress no longer vanishes there, so the inner disk
    /// is brighter and the flux at the edge is finite. The torque is `j` times the
    /// angular momentum the gas carries through the edge, W = j Ṁ L_isco. Units of
    /// Ṁ / M², as pageThorneFlux. From conservation of energy and angular momentum
    /// (Page & Thorne 1974, eqs. 11–12 with a boundary term):
    ///   F = −Ω,r / (4π √−g (E − ΩL)²) [∫ (E − ΩL) L,r dr + (E − ΩL)_isco W/Ṁ],
    /// with √−g = r in the equatorial plane (also for Kerr–Newman).
    public static func torqueFlux(_ r: Double, a: Double, q: Double = 0, j: Double) -> Double {
        let a = clampSpin(a, q)
        let ri = isco(a: a, q: q)
        if r <= ri || j == 0.0 { return 0.0 }
        let (ei, li) = circularEL(ri, a: a, q: q)
        let oi = circularOmega(ri, a: a, q: q).omega
        let (e, l) = circularEL(r, a: a, q: q)
        let (om, dom) = circularOmega(r, a: a, q: q)
        let em = e - om * l
        return -dom / (4.0 * Double.pi * r * em * em) * (ei - oi * li) * j * li
    }

    /// Flux from one face with an inner-edge torque: Novikov–Thorne plus Agol–Krolik.
    public static func diskFlux(_ r: Double, a: Double, q: Double = 0, j: Double) -> Double {
        pageThorneFlux(r, a: a, q: q) + torqueFlux(r, a: a, q: q, j: j)
    }

    /// Accretion efficiency with an inner-edge torque: 1 − E_isco + Ω_isco j L_isco.
    public static func efficiency(a: Double, q: Double = 0, j: Double) -> Double {
        let ri = isco(a: a, q: q)
        let (e, l) = circularEL(ri, a: a, q: q)
        return 1.0 - e + j * l * keplerOmega(ri, a: a, q: q)
    }

    /// Electron-scattering optical depth from the midplane to the surface, κ_es Σ / 2,
    /// in the radiation-pressure-dominated inner region of a Shakura–Sunyaev disk:
    ///   τ = 8η r^{3/2} / (27 α ṁ J(r)),  J = 1 − (1 − j) √(r_in / r),
    /// with ṁ = L / L_Edd and r in GM/c². (From H = 3κṀJ/(8πc), νΣ = ṀJ/(3π),
    /// ν = αH²Ω; κ cancels. Newtonian in form, with the torque's boundary term; the
    /// charge enters only through r_in and η.)
    public static func ssOpticalDepth(_ r: Double, a: Double, q: Double = 0, mdotEdd: Double, alpha: Double, j: Double) -> Double {
        let ri = isco(a: a, q: q)
        let jr = max(1.0 - (1.0 - j) * (ri / max(r, ri)).squareRoot(), 1e-6)
        return 8.0 * efficiency(a: a, q: q, j: j) * pow(r, 1.5) / (27.0 * alpha * mdotEdd * jr)
    }

    /// Half-thickness over radius of that region: H/r = (3/2)(ṁ/η) J(r) / r.
    public static func ssThickness(_ r: Double, a: Double, q: Double = 0, mdotEdd: Double, j: Double) -> Double {
        let ri = isco(a: a, q: q)
        let jr = max(1.0 - (1.0 - j) * (ri / max(r, ri)).squareRoot(), 0.0)
        return 1.5 * mdotEdd / efficiency(a: a, q: q, j: j) * jr / r
    }

    /// Radial velocity u^r of gas plunging from the innermost stable orbit with its
    /// energy and angular momentum (Cunningham 1975), at r inside it. Negative.
    /// u^r = −√R / r², R = (E(r² + a²) − aL)² − Δ(r² + (L − aE)²), Δ = r² − 2r + a² + q².
    public static func plungeUr(_ r: Double, a: Double, q: Double = 0) -> Double {
        let ri = isco(a: a, q: q)
        if r >= ri { return 0.0 }
        let (e, l) = circularEL(ri, a: a, q: q)
        let (r2, a2) = (r * r, a * a)
        let delta = r2 - 2.0 * r + a2 + q * q
        let aa = e * (r2 + a2) - a * l
        let lae = l - a * e
        return -max(aa * aa - delta * (r2 + lae * lae), 0.0).squareRoot() / r2
    }

    /// Temperature of plunging gas relative to its value at the innermost stable orbit.
    /// The flow is taken as adiabatic and radiation-dominated (γ = 4/3, T ∝ ρ^{1/3}), at
    /// constant thickness, so ρ ∝ 1 / (r |u^r|) by conservation of mass. At the edge the
    /// gas still drifts inwards at the speed of the disk's own accretion, taken as
    /// 0.01 c, which keeps the ratio finite and continuous. (After Mummery & Balbus
    /// 2019, who find T falling steeply through the plunge.)
    public static func plungeTemperature(_ r: Double, a: Double, q: Double = 0) -> Double {
        let drift = 0.01
        let ri = isco(a: a, q: q)
        if r >= ri { return 1.0 }
        return cbrt((ri * drift) / (r * (abs(plungeUr(r, a: a, q: q)) + drift)))
    }
}
