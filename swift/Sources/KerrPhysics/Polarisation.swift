import Foundation

/// Linear polarisation carried from the emitting gas to the camera.
///
/// Along a null geodesic of Kerr the Walker–Penrose quantity
///   κ = κ₁ + iκ₂ = (A − iB)(r − i a cos θ),
///   A = (kᵗfʳ − kʳfᵗ) + a sin²θ (kʳf^φ − k^φfʳ),
///   B = [(r² + a²)(k^φf^θ − k^θf^φ) − a (kᵗf^θ − k^θfᵗ)] sin θ
/// (Boyer–Lindquist components) is conserved by the photon momentum k and a
/// parallel-transported polarisation vector f ⊥ k (Walker & Penrose 1970;
/// Chandrasekhar 1983; Himwich et al. 2020). So the polarisation direction the
/// camera sees follows from κ at the emitter alone: of the directions in the
/// camera's screen, it is the one whose κ is a real multiple of the emitted κ.
/// No transport along the ray is needed (Faraday rotation is not included).
///
/// Kerr–Newman. κ comes from the Killing–Yano tensor of the type-D spacetime, which is
/// the same for Kerr–Newman as for Kerr (the bivectors l∧n and m∧m̄ of the Kinnersley
/// tetrad do not involve Δ), so κ keeps exactly the form above, with no charge in it, for
/// neutral photons (Walker & Penrose 1970 treat the type-D vacuum and electrovac cases
/// alike). The charge enters only through the coordinate change from the Kerr–Schild chart
/// to Boyer–Lindquist (Δ = r² − 2r + a² + q², F' = (2r − q²)/Δ). Checked by transporting f
/// along a Kerr–Newman geodesic in the tests.
public enum Polarisation {
    public typealias V3 = Kerr.V3
    public typealias V4 = Kerr.V4

    /// Boyer–Lindquist r, θ and components (t, r, θ, φ) of a vector given in a
    /// Kerr–Schild chart (spin `a` as it enters the chart, i.e. Kerr.metricS's `a`, side
    /// `sig`; see Kerr.metricS). In these charts x + iy = (r + i a_c) e^{iφ_c} sin θ,
    /// z = r cos θ, and t = T + σ F(r), φ = −φ_c − σ G(r) with F' = (2r − q²)/Δ, G' = a/Δ,
    /// a = −σ a_c (physical spin), Δ = r² − 2r + a² + q².
    public static func chartToBL(_ x: V3, _ v: V4, a ac: Double, q: Double = 0, sig: Double) -> (r: Double, theta: Double, v: V4) {
        let a = -sig * ac
        let r = Kerr.ksR(x, a: ac)
        let rho2 = x.x * x.x + x.y * x.y + x.z * x.z
        let vr = (r * r * (x.x * v[1] + x.y * v[2] + x.z * v[3]) + ac * ac * x.z * v[3]) / (r * (2.0 * r * r - rho2 + ac * ac))
        let ct = min(max(x.z / r, -1.0), 1.0)
        let st = max(1.0 - ct * ct, 1e-12).squareRoot()
        let vth = (ct * vr - v[3]) / (r * st)

        // e^{iφ} = (x + iy) / ((r + i ac) sin θ)
        let (dr, di) = (r * st, ac * st)
        let den = dr * dr + di * di
        let (er, ei) = ((x.x * dr + x.y * di) / den, (x.y * dr - x.x * di) / den)

        // w = (vx + i vy) e^{−iφ} − vr sin θ − (r + i ac) cos θ vθ = i (r + i ac) sin θ v^φ
        let (wr, wi) = (v[1] * er + v[2] * ei - vr * st - r * ct * vth, v[2] * er - v[1] * ei - ac * ct * vth)

        // i (r + i ac) sin θ = (−ac + i r) sin θ
        let (qr, qi) = (-ac * st, r * st)
        let vphc = (wr * qr + wi * qi) / (qr * qr + qi * qi)
        let delta = r * r - 2.0 * r + a * a + q * q
        let vt = v[0] - sig * (2.0 * r - q * q) / delta * vr
        let vph = -vphc - sig * a / delta * vr

        return (r, acos(ct), V4(vt, vr, vth, vph))
    }

    /// Walker–Penrose constant (κ₁, κ₂) of momentum `k` and polarisation `f`, both
    /// in Boyer–Lindquist components at (r, θ), physical spin `a`. The same expression
    /// holds for Kerr–Newman (see the type's documentation), so it takes no charge.
    public static func walkerPenrose(r: Double, theta th: Double, a: Double, k: V4, f: V4) -> SIMD2<Double> {
        let (s, c) = (sin(th), cos(th))
        let aa = (k[0] * f[1] - k[1] * f[0]) + a * s * s * (k[1] * f[3] - k[3] * f[1])
        let bb = ((r * r + a * a) * (k[3] * f[2] - k[2] * f[3]) - a * (k[0] * f[2] - k[2] * f[0])) * s

        // (A − iB)(r − i a cos θ)
        return SIMD2(aa * r - bb * a * c, -aa * a * c - bb * r)
    }

    /// κ for vectors given in a chart (see chartToBL).
    public static func kappaChart(_ x: V3, k: V4, f: V4, a ac: Double, q: Double = 0, sig: Double) -> SIMD2<Double> {
        let (r, th, kb) = chartToBL(x, k, a: ac, q: q, sig: sig)
        let fb = chartToBL(x, f, a: ac, q: q, sig: sig).v

        return walkerPenrose(r: r, theta: th, a: -sig * ac, k: kb, f: fb)
    }

    /// Polarisation angle in the camera's screen: given κ of the screen axes e₁, e₂
    /// (each ⊥ k at the camera) and the emitted κ, the angle from e₁ towards e₂ of the
    /// direction whose κ is a real multiple of the emitted one.
    public static func screenAngle(_ k1: SIMD2<Double>, _ k2: SIMD2<Double>, emitted kem: SIMD2<Double>) -> Double {
        // Im(κ_i conj κ_em)
        func im(_ q: SIMD2<Double>) -> Double { q[1] * kem[0] - q[0] * kem[1] }

        // c₁ e₁ + c₂ e₂ with (c₁, c₂) ∝ (Im κ₂ κ̄_em, −Im κ₁ κ̄_em)
        return atan2(-im(k1), im(k2))
    }

    /// Lower a chart vector with g = η + f l l (as launch() and lowerChart() in the shader).
    public static func lowerChart(_ x: V3, _ v: V4, a ac: Double, q: Double = 0, sig: Double) -> V4 {
        let (pt, p) = Kerr.lowerS(x, v, a: ac, q: q, sig: sig)
        return V4(pt, p.x, p.y, p.z)
    }

    /// ε^{μνρσ} u_ν k_ρ b_σ for covariant u, k, b (√−g = 1 in Kerr–Schild, also for
    /// Kerr–Newman since det g = −1 for any g = η + f l⊗l with l null): the synchrotron
    /// electric vector, ⊥ k and b in the gas frame (as epsilon3() in the shader).
    public static func epsilon3(_ u: V4, _ k: V4, _ b: V4) -> V4 {
        func det(_ i: Int, _ j: Int, _ l: Int) -> Double {
            let (a, bb, c) = (V3(u[i], u[j], u[l]), V3(k[i], k[j], k[l]), V3(b[i], b[j], b[l]))
            return a[0] * (bb[1] * c[2] - bb[2] * c[1]) - a[1] * (bb[0] * c[2] - bb[2] * c[0]) + a[2] * (bb[0] * c[1] - bb[1] * c[0])
        }

        return V4(-det(1, 2, 3), det(0, 2, 3), -det(0, 1, 3), det(0, 1, 2))
    }
}
