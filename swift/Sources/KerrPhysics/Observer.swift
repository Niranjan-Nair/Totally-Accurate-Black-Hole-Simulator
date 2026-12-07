// Ported from ../src/observer.rs, with the hole's charge q (Kerr–Newman) threaded through.
import Foundation

/// The camera as a physical observer.
///
/// The observer rides a rocket: with the engines idle it sits in the local
/// reference frame of `Kerr.referenceFrame` (static where that is possible), so
/// gravity never pulls it anywhere. Thrust changes its velocity relative to that
/// frame. The 4-velocity that results is used for everything the observer sees —
/// aberration, Doppler shift and beaming — and for how its clock runs against
/// coordinate time.
///
/// Every method takes the physical spin `a` (signed) and the charge `q` (Q/M, default 0);
/// a² + q² ≤ 1. Internally, as in the Rust, the outside of the hole is carried in the
/// time-reversed "T chart" (`Kerr.metric(x, a: −a, q: q)`), and a plunge through the
/// horizon in the chart regular on the future horizon (`Kerr.metricS(x, a: a, q: q, sig: −1)`).
/// (The Rust field `q`, the camera's orientation quaternion, is `orientation` here, so
/// that `q` always means the charge.)
public struct Observer {
    public typealias V3 = Kerr.V3
    public typealias V4 = Kerr.V4
    /// Quaternion (w, x, y, z).
    public typealias Quat = SIMD4<Double>

    // MARK: - Quaternions and small vector helpers

    static func qmul(_ a: Quat, _ b: Quat) -> Quat {
        Quat(a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
             a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
             a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1],
             a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0])
    }

    static func qaxis(_ axis: V3, _ angle: Double) -> Quat {
        let (s, c) = (sin(0.5 * angle), cos(0.5 * angle))
        return Quat(c, axis[0] * s, axis[1] * s, axis[2] * s)
    }

    static func qnorm(_ q: Quat) -> Quat {
        let n = (q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]).squareRoot()
        return Quat(q[0] / n, q[1] / n, q[2] / n, q[3] / n)
    }

    /// Rotation matrix, row-major: m[i][j] maps camera axis j to frame axis i.
    public static func qmat(_ q: Quat) -> [[Double]] {
        let (w, x, y, z) = (q[0], q[1], q[2], q[3])
        return [
            [1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y - w * z), 2.0 * (x * z + w * y)],
            [2.0 * (x * y + w * z), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z - w * x)],
            [2.0 * (x * z - w * y), 2.0 * (y * z + w * x), 1.0 - 2.0 * (x * x + y * y)],
        ]
    }

    static func cross(_ a: V3, _ b: V3) -> V3 {
        V3(a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
    }

    static func unit(_ a: V3) -> V3 {
        let n = (a[0] * a[0] + a[1] * a[1] + a[2] * a[2]).squareRoot()
        return V3(a[0] / n, a[1] / n, a[2] / n)
    }

    static func quatFromColumns(_ r: V3, _ u: V3, _ b: V3) -> Quat {
        let (m00, m01, m02) = (r[0], u[0], b[0])
        let (m10, m11, m12) = (r[1], u[1], b[1])
        let (m20, m21, m22) = (r[2], u[2], b[2])
        let tr = m00 + m11 + m22
        let q: Quat
        if tr > 0.0 {
            let s = (tr + 1.0).squareRoot() * 2.0
            q = Quat(0.25 * s, (m21 - m12) / s, (m02 - m20) / s, (m10 - m01) / s)
        } else if m00 > m11 && m00 > m22 {
            let s = (1.0 + m00 - m11 - m22).squareRoot() * 2.0
            q = Quat((m21 - m12) / s, 0.25 * s, (m01 + m10) / s, (m02 + m20) / s)
        } else if m11 > m22 {
            let s = (1.0 + m11 - m00 - m22).squareRoot() * 2.0
            q = Quat((m02 - m20) / s, (m01 + m10) / s, 0.25 * s, (m12 + m21) / s)
        } else {
            let s = (1.0 + m22 - m00 - m11).squareRoot() * 2.0
            q = Quat((m10 - m01) / s, (m02 + m20) / s, (m12 + m21) / s, 0.25 * s)
        }
        return qnorm(q)
    }

    @inline(__always) static func allFinite(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }

    /// Rust's `(x.ceil() as usize).clamp(lo, hi)`: NaN and negatives saturate to lo.
    @inline(__always) static func stepCount(_ v: Double, _ lo: Int, _ hi: Int) -> Int {
        let c = v.rounded(.up)
        if !(c >= Double(lo)) { return lo }
        if c >= Double(hi) { return hi }
        return Int(c)
    }

    // MARK: - Types

    public struct Controls: Sendable {
        /// Thrust in camera axes: (right, up, forward), each in [-1, 1].
        public var thrust: V3
        /// Roll rate in [-1, 1].
        public var roll: Double
        public var brake: Bool
        public init(thrust: V3 = .zero, roll: Double = 0, brake: Bool = false) {
            (self.thrust, self.roll, self.brake) = (thrust, roll, brake)
        }
    }

    /// State while falling through the horizon. The chart used everywhere else stops
    /// at the future horizon, so here the observer is carried in the Kerr-Schild chart
    /// that is regular there (`Kerr.metricS(x, a: spin, q: q, sig: −1)`, reversed time).
    /// That chart is the physical ingoing Kerr–Schild chart (t, x, y, z) of spin a with
    /// T = −t: a vector's components there are (−v^t, v^x, v^y, v^z).
    public struct Plunge: Sendable {
        /// 4-velocity, future-directed in reversed time (the physical one is its negative).
        public var u: V4
        /// Camera axes right, up, back: an orthonormal triad in the observer's rest frame.
        public var cam: [V4]
        /// Reached the inner horizon (or the singularity when there is neither spin nor charge).
        public var ended: Bool
        public init(u: V4, cam: [V4], ended: Bool) { (self.u, self.cam, self.ended) = (u, cam, ended) }
    }

    /// Where a plunge starts and where it is handed back to the outside chart.
    public static let plungeIn: Double = 1.2
    public static let plungeOut: Double = 2.0
    static let chartTurn: Double = 1.0

    /// Move a point and vectors at it between the outside chart and the plunge chart.
    /// The two differ by a radius-dependent turn about the spin axis and a
    /// radius-dependent shift of the time coordinate.
    ///
    /// The outside chart (T, spin −a) is the time reverse of the *outgoing* Kerr–Schild
    /// chart, the plunge chart (T, spin a, sig −1) that of the *ingoing* one. In
    /// Boyer–Lindquist terms they differ by dt = 2(2r − q²)/Δ dr and dφ = 2a/Δ dr, with
    /// Δ = r² − 2r + a² + q² (Kerr: 4r/Δ and 2a/Δ), plus the static twist 2 atan(a/r) of the
    /// Cartesian axes, x + iy = (r ∓ ia) e^{iφ} sin θ. With r± = 1 ± √(1 − a² − q²),
    /// ∫ 2a/Δ dr = a/√(1 − a² − q²) ln|(r − r₊)/(r − r₋)|.
    public static func switchChart(_ x: V3, _ vecs: inout [V4], a: Double, q: Double = 0, toPlunge: Bool) -> V3 {
        let s = toPlunge ? 1.0 : -1.0
        let r = Kerr.ksR(x, a: a)
        let (r2, a2, q2) = (r * r, a * a, q * q)
        let delta = r2 - 2.0 * r + a2 + q2
        let root = fmax(1.0 - a2 - q2, 1e-12).squareRoot()
        let psi = a / root * log(abs((r - 1.0 - root) / (r - 1.0 + root)))
        let turn = s * chartTurn * (psi + 2.0 * atan(a / r))
        let dturn = s * chartTurn * (2.0 * a / delta - 2.0 * a / (r2 + a2))
        let dtime = -s * 2.0 * (2.0 * r - q2) / delta
        let invS = 1.0 / (r2 * r2 + a2 * x[2] * x[2])
        let gr = V3(r2 * r * x[0] * invS, r2 * r * x[1] * invS, r * x[2] * (r2 + a2) * invS)
        let (sn, c) = (sin(turn), cos(turn))
        let xn = V3(c * x[0] - sn * x[1], sn * x[0] + c * x[1], x[2])
        for i in vecs.indices {
            let v = vecs[i]
            let vr = gr[0] * v[1] + gr[1] * v[2] + gr[2] * v[3]
            vecs[i] = V4(v[0] + dtime * vr, c * v[1] - sn * v[2] - dturn * vr * xn[1], sn * v[1] + c * v[2] + dturn * vr * xn[0], v[3])
        }
        return xn
    }

    // MARK: - State

    public var pos: V3
    /// Proper velocity γβ relative to the reference frame, in that frame's axes.
    public var w: V3
    /// Camera orientation (the Rust `q`).
    public var orientation: Quat
    /// Coordinate (far-away) time and the observer's own proper time, in M.
    public var t: Double
    public var tau: Double
    /// dt/dτ over the last step.
    public var timeDilation: Double
    /// Forced angular velocity of the reference frame (frame dragging), physical sign.
    public var drag: Double
    /// Rocket off: follow a geodesic instead of holding against gravity.
    public var free: Bool
    public var plunge: Plunge?
    var pendingYaw: Double
    var pendingPitch: Double

    public static let maxProperSpeed: Double = 70.7 // β ≈ 0.9999

    public init(lookingAtHole pos: V3) {
        self.pos = pos
        w = .zero
        orientation = Quat(1, 0, 0, 0)
        t = 0
        tau = 0
        timeDilation = 1
        drag = 0
        free = false
        plunge = nil
        pendingYaw = 0
        pendingPitch = 0
        aim(-pos)
    }

    public static func lookingAtHole(_ pos: V3) -> Observer { Observer(lookingAtHole: pos) }

    /// Point the camera along `dir` with the spin axis as "up".
    public mutating func aim(_ dir: V3) {
        let f = Observer.unit(dir)
        let upHint = abs(f[2]) > 0.999 ? V3(0, 1, 0) : V3(0, 0, 1)
        let r = Observer.unit(Observer.cross(f, upHint))
        let u = Observer.cross(r, f)
        orientation = Observer.quatFromColumns(r, u, -f)
    }

    /// The hovering observer cannot exist at the horizon; keep a small stand-off,
    /// and stay within a few thousand M of the hole.
    mutating func keepOutside(a: Double, q: Double) {
        if !(Observer.allFinite(pos) && Observer.allFinite(w)) {
            pos = V3(0, -40, 4)
            w = .zero
        }
        let rMin = Kerr.horizon(a: a, q: q) + 0.06
        for _ in 0..<16 {
            let r = Kerr.ksR(pos, a: a)
            if r >= rMin {
                break
            }
            let far = (pos.x * pos.x + pos.y * pos.y + pos.z * pos.z).squareRoot()
            if far < 1e-6 {
                pos = V3(0, -(rMin * rMin + a * a).squareRoot(), 0)
                continue
            }
            let n = pos / far
            let inward = (w * n).sum()
            if inward < 0.0 {
                w -= inward * n
            }
            let k = 1.0 + fmax(1.05 * (rMin - r) / fmax(r, 0.2), 0.01)
            pos *= k
        }
        let far = (pos.x * pos.x + pos.y * pos.y + pos.z * pos.z).squareRoot()
        if far > 4000.0 {
            pos *= 4000.0 / far
        }
    }

    /// 4-velocity in the T chart, pointing along increasing T (that is, the
    /// worldline traversed backwards): U = γ u_ref − w^i e_i.
    public func uRevAt(_ x: V3, a: Double, q: Double = 0) -> V4 {
        let fr = Kerr.referenceFrame(x, a: a, q: q)
        var u = gamma() * fr.u
        for i in 0..<3 {
            u -= w[i] * fr.e[i]
        }
        return u
    }

    /// Set the velocity from a T-chart 4-velocity at the current position.
    mutating func setURev(_ u: V4, a: Double, q: Double) {
        let fr = Kerr.referenceFrame(pos, a: a, q: q)
        let g = Kerr.metric(pos, a: -a, q: q)
        for i in 0..<3 {
            w[i] = -Kerr.dot(g, u, fr.e[i])
        }
    }

    /// One RK4 step of the timelike geodesic through (x, p) in the T chart (spin `at` = −a).
    static func geodesicStep(_ x: V3, _ p: V3, pt: Double, h: Double, at: Double, q: Double) -> (V3, V3, Double) {
        let (a1, b1, t1) = Kerr.geodesicRHS(x, p, pt: pt, a: at, q: q)
        let (a2, b2, t2) = Kerr.geodesicRHS(x + 0.5 * h * a1, p + 0.5 * h * b1, pt: pt, a: at, q: q)
        let (a3, b3, t3) = Kerr.geodesicRHS(x + 0.5 * h * a2, p + 0.5 * h * b2, pt: pt, a: at, q: q)
        let (a4, b4, t4) = Kerr.geodesicRHS(x + h * a3, p + h * b3, pt: pt, a: at, q: q)
        let xn = x + h / 6.0 * (a1 + 2.0 * a2 + 2.0 * a3 + a4)
        let pn = p + h / 6.0 * (b1 + 2.0 * b2 + 2.0 * b3 + b4)
        return (xn, pn, (t1 + 2.0 * t2 + 2.0 * t3 + t4) / 6.0)
    }

    /// Free fall for proper time `dtau`. Returns the coordinate time that passed.
    mutating func fall(_ dtau: Double, a: Double, q: Double) -> Double {
        let at = -a
        let n = Observer.stepCount(dtau / (0.02 * (Kerr.ksR(pos, a: a) - Kerr.horizon(a: a, q: q))), 1, 400)
        // λ runs backwards along the worldline in the T chart, so step by −dτ.
        let h = -dtau / Double(n)
        let (pt, p0) = Kerr.lower(pos, uRevAt(pos, a: a, q: q), a: at, q: q)
        var p = p0
        var x = pos
        var dt = 0.0
        for _ in 0..<n {
            let (xn, pn, rate) = Observer.geodesicStep(x, p, pt: pt, h: h, at: at, q: q)
            if !(Observer.allFinite(xn) && Observer.allFinite(pn)) || Kerr.ksR(xn, a: a) < Kerr.horizon(a: a, q: q) + 0.5 * Observer.plungeIn {
                break // the plunge chart takes over on the next frame
            }
            x = xn
            p = pn
            dt -= h * rate
        }
        let (dx, _, rate) = Kerr.geodesicRHS(x, p, pt: pt, a: at, q: q)
        pos = x
        setURev(V4(rate, dx[0], dx[1], dx[2]), a: a, q: q)
        timeDilation = rate
        return dt
    }

    /// The observer's own rest triad, built from the reference frame by a boost.
    public func restTriad(_ fr: Kerr.Frame) -> [V4] {
        let g = gamma()
        var we = V4.zero
        for j in 0..<3 {
            we += w[j] * fr.e[j]
        }
        var e = [V4](repeating: .zero, count: 3)
        for i in 0..<3 {
            e[i] = fr.e[i] + w[i] / (g + 1.0) * we - w[i] * fr.u
        }
        return e
    }

    mutating func enterPlunge(a: Double, q: Double) {
        let fr = Kerr.referenceFrame(pos, a: a, q: q)
        let (e, m) = (restTriad(fr), Observer.qmat(orientation))
        var v: [V4] = [uRevAt(pos, a: a, q: q), .zero, .zero, .zero]
        for j in 0..<3 {
            for k in 0..<4 {
                var s = 0.0
                for i in 0..<3 { s += m[i][j] * e[i][k] }
                v[j + 1][k] = s
            }
        }
        pos = Observer.switchChart(pos, &v, a: a, q: q, toPlunge: true)
        plunge = Plunge(u: v[0], cam: [v[1], v[2], v[3]], ended: false)
    }

    /// Back to the outside chart; only meaningful outside the horizon.
    mutating func exitPlunge(a: Double, q: Double) {
        guard let pl = plunge else { return }
        plunge = nil
        var v = [pl.u, pl.cam[0], pl.cam[1], pl.cam[2]]
        pos = Observer.switchChart(pos, &v, a: a, q: q, toPlunge: false)
        setURev(v[0], a: a, q: q)
        let fr = Kerr.referenceFrame(pos, a: a, q: q)
        let (e, g) = (restTriad(fr), Kerr.metric(pos, a: -a, q: q))
        func col(_ j: Int) -> V3 { V3(Kerr.dot(g, v[j + 1], e[0]), Kerr.dot(g, v[j + 1], e[1]), Kerr.dot(g, v[j + 1], e[2])) }
        orientation = Observer.quatFromColumns(Observer.unit(col(0)), Observer.unit(col(1)), Observer.unit(col(2)))
    }

    /// Velocity relative to the reference observers while in the plunge chart (outside only).
    func plungeW(a: Double, q: Double) -> V3 {
        guard let pl = plunge else { return w }
        var v = [pl.u]
        let x = Observer.switchChart(pos, &v, a: a, q: q, toPlunge: false)
        let (fr, g) = (Kerr.referenceFrame(x, a: a, q: q), Kerr.metric(x, a: -a, q: q))
        return V3(-Kerr.dot(g, v[0], fr.e[0]), -Kerr.dot(g, v[0], fr.e[1]), -Kerr.dot(g, v[0], fr.e[2]))
    }

    /// Free fall in the plunge chart. Returns the coordinate time that passed.
    mutating func plungeStep(_ dtau: Double, a: Double, q: Double) -> Double {
        guard var pl = plunge else { return 0.0 }
        if pl.ended || dtau <= 0.0 {
            return 0.0
        }
        let rEnd = fmax(Kerr.innerHorizon(a: a, q: q) + 0.04, 0.08)
        func rhs(_ x: V3, _ p: V3, _ pt: Double) -> (dx: V3, dp: V3, dt: Double) {
            Kerr.geodesicRHSS(x, p, pt: pt, a: a, q: q, sig: -1.0)
        }
        func step(_ x: V3, _ p: V3, _ pt: Double, _ h: Double) -> (V3, V3, Double) {
            let (a1, b1, t1) = rhs(x, p, pt)
            let (a2, b2, t2) = rhs(x + 0.5 * h * a1, p + 0.5 * h * b1, pt)
            let (a3, b3, t3) = rhs(x + 0.5 * h * a2, p + 0.5 * h * b2, pt)
            let (a4, b4, t4) = rhs(x + h * a3, p + h * b3, pt)
            let xn = x + h / 6.0 * (a1 + 2.0 * a2 + 2.0 * a3 + a4)
            let pn = p + h / 6.0 * (b1 + 2.0 * b2 + 2.0 * b3 + b4)
            return (xn, pn, (t1 + 2.0 * t2 + 2.0 * t3 + t4) / 6.0)
        }
        let n = Observer.stepCount(dtau / (0.01 * Kerr.ksR(pos, a: a)), 1, 400)
        let h = -dtau / Double(n)
        let (pt, p0) = Kerr.lowerS(pos, pl.u, a: a, q: q, sig: -1.0)
        var p = p0
        var x = pos
        var dt = 0.0
        for _ in 0..<n {
            let (xn, pn, rate) = step(x, p, pt, h)
            if !(Observer.allFinite(xn) && Observer.allFinite(pn)) || Kerr.ksR(xn, a: a) < rEnd {
                pl.ended = true
                break
            }
            // The camera is a gyroscope: its axes are parallel-transported along the
            // worldline (Marck 1983), so it turns with the geometry, not the chart.
            let dx4 = V4(-h * rate, xn[0] - x[0], xn[1] - x[1], xn[2] - x[2])
            Kerr.transportManyS(x, dx: dx4, vs: &pl.cam, a: a, q: q, sig: -1.0)
            x = xn
            p = pn
            dt -= h * rate
        }
        let (dx, _, rate) = rhs(x, p, pt)
        pos = x
        timeDilation = rate
        let g = Kerr.metricS(x, a: a, q: q, sig: -1.0)
        var u = V4(rate, dx[0], dx[1], dx[2])
        u *= 1.0 / fmax(-Kerr.dot(g, u, u), 1e-12).squareRoot()
        pl.u = u
        // Remove the integration's small drift: keep the axes orthogonal to the new
        // 4-velocity and to each other.
        for j in 0..<3 {
            var c = pl.cam[j]
            c += Kerr.dot(g, c, u) * u
            for i in 0..<j {
                c -= Kerr.dot(g, c, pl.cam[i]) * pl.cam[i]
            }
            c *= 1.0 / fmax(Kerr.dot(g, c, c), 1e-12).squareRoot()
            pl.cam[j] = c
        }
        plunge = pl
        return dt
    }

    /// Put the observer on the prograde (+φ) circular orbit at its present radius, in
    /// the equatorial plane, with the rocket off.
    public mutating func enterOrbit(a: Double, q: Double = 0) {
        if plunge != nil {
            return
        }
        let r = fmax(Kerr.ksR(pos, a: a), Kerr.photonOrbit(a: a, q: q, prograde: true) + 0.05)
        let rho = (pos[0] * pos[0] + pos[1] * pos[1]).squareRoot()
        let (c, s) = rho > 1e-9 ? (pos[0] / rho, pos[1] / rho) : (0.0, -1.0)
        let big = (r * r + a * a).squareRoot()
        pos = V3(big * c, big * s, 0.0)
        let om = Kerr.keplerOmega(r, a: a, q: q)
        // Physical u ∝ ∂_t + Ω ∂_φ; in the T chart the spatial part changes sign.
        var u = V4(1.0, om * pos[1], -om * pos[0], 0.0)
        u *= 1.0 / (-Kerr.dot(Kerr.metric(pos, a: -a, q: q), u, u)).squareRoot()
        setURev(u, a: a, q: q)
        free = true
    }

    /// Eigenvalues of the tidal tensor E_ij in this observer's rest frame, ascending,
    /// in units of 1/M²: the relative acceleration of two points ξ apart is −E ξ, so
    /// a negative eigenvalue stretches along its axis and a positive one squeezes.
    /// (With charge the trace is no longer zero: it is the electromagnetic energy
    /// density's Ricci part, q²/r⁴ for a static Reissner–Nordström observer.)
    public func tidal(a: Double, q: Double = 0) -> V3 {
        let ev: V3
        if let pl = plunge {
            ev = Kerr.sym3Eigenvalues(Kerr.tidalTensorS(pos, u: pl.u, e: pl.cam, a: a, q: q, sig: -1.0))
        } else {
            let fr = Kerr.referenceFrame(pos, a: a, q: q)
            let e = restTriad(fr)
            ev = Kerr.sym3Eigenvalues(Kerr.tidalTensorS(pos, u: uRevAt(pos, a: a, q: q), e: e, a: -a, q: q, sig: 1.0))
        }
        return Observer.allFinite(ev) ? ev : .zero
    }

    /// Magnitude of the proper acceleration the rocket supplies to hold this
    /// course, in units of 1/M: how far the path departs from free fall.
    public func feltAcceleration(a: Double, q: Double = 0) -> Double {
        if free {
            return 0.0
        }
        let (at, h) = (-a, 1e-4)
        let u0 = uRevAt(pos, a: a, q: q)
        // Held course: same velocity relative to the reference observers, a moment later.
        let x1 = V3(pos[0] - h * u0[1], pos[1] - h * u0[2], pos[2] - h * u0[3])
        let held = uRevAt(x1, a: a, q: q)
        // Free fall from the same start.
        let (pt, p) = Kerr.lower(pos, u0, a: at, q: q)
        let (xg, pg, _) = Observer.geodesicStep(pos, p, pt: pt, h: -h, at: at, q: q)
        let (dx, _, rate) = Kerr.geodesicRHS(xg, pg, pt: pt, a: at, q: q)
        let d = V4((held[0] - rate) / h, (held[1] - dx[0]) / h, (held[2] - dx[1]) / h, (held[3] - dx[2]) / h)
        let v = Kerr.dot(Kerr.metric(x1, a: at, q: q), d, d)
        return v.isFinite ? fmax(v, 0.0).squareRoot() : 0.0
    }

    public mutating func look(yaw: Double, pitch: Double) {
        pendingYaw += yaw
        pendingPitch += pitch
    }

    public func speed() -> Double {
        let w2 = w[0] * w[0] + w[1] * w[1] + w[2] * w[2]
        return (w2 / (1.0 + w2)).squareRoot()
    }

    public func gamma() -> Double {
        (1.0 + w[0] * w[0] + w[1] * w[1] + w[2] * w[2]).squareRoot()
    }

    public func beta() -> V3 {
        w / gamma()
    }

    /// Advance by `dt` seconds of wall-clock time. `rate` is proper time (in M) per
    /// second, `accel` the change of γβ per second at full thrust.
    /// Returns true if anything the image depends on changed.
    @discardableResult
    public mutating func step(_ dt: Double, _ c: Controls, a: Double, q: Double = 0, rate: Double, accel: Double) -> Bool {
        var changed = false

        // Orientation: rotations about the camera's own axes.
        let roll = c.roll * 1.2 * dt
        if pendingYaw != 0.0 || pendingPitch != 0.0 || roll != 0.0 {
            let dq = Observer.qmul(Observer.qmul(Observer.qaxis(V3(0, 1, 0), pendingYaw), Observer.qaxis(V3(1, 0, 0), pendingPitch)), Observer.qaxis(V3(0, 0, 1), roll))
            orientation = Observer.qnorm(Observer.qmul(orientation, dq))
            if var pl = plunge {
                let (m, old) = (Observer.qmat(dq), pl.cam)
                for j in 0..<3 {
                    var v = V4.zero
                    for i in 0..<3 { v += m[i][j] * old[i] }
                    pl.cam[j] = v
                }
                plunge = pl
            }
            pendingYaw = 0.0
            pendingPitch = 0.0
            changed = true
        }

        // Thrust.
        let m = Observer.qmat(orientation)
        let local = V3(c.thrust[0], c.thrust[1], -c.thrust[2])
        if local != .zero {
            for i in 0..<3 {
                w[i] += (m[i][0] * local[0] + m[i][1] * local[1] + m[i][2] * local[2]) * accel * dt
            }
        }
        if c.brake {
            w *= exp(-5.0 * dt)
            if gamma() - 1.0 < 1e-7 {
                w = .zero
            }
        }
        let ws = (gamma() * gamma() - 1.0).squareRoot()
        if ws > Observer.maxProperSpeed {
            w *= Observer.maxProperSpeed / ws
        }

        // Through the horizon: near it, free fall is carried in the chart that crosses it.
        let rh = Kerr.horizon(a: a, q: q)
        if plunge != nil {
            let r = Kerr.ksR(pos, a: a)
            if r > rh + Observer.plungeOut || (!free && r > rh + 0.1) {
                exitPlunge(a: a, q: q)
            } else {
                free = true // inside, no rocket can hold you
            }
        } else if free && Kerr.ksR(pos, a: a) < rh + Observer.plungeIn {
            enterPlunge(a: a, q: q)
        }
        if plunge != nil {
            // Slowed so the last moments can be watched.
            let dtau = dt * fmin(rate, 0.35)
            t += plungeStep(dtau, a: a, q: q)
            tau += dtau
            let r = Kerr.ksR(pos, a: a)
            if r > rh + 0.05 {
                w = plungeW(a: a, q: q)
                var v: [V4] = [.zero]
                drag = Kerr.referenceFrame(Observer.switchChart(pos, &v, a: a, q: q, toPlunge: false), a: a, q: q).omega
            } else {
                drag = 0.0
            }
            return changed || (dtau > 0.0 && !(plunge?.ended ?? false))
        }

        // The spin (or charge) may have been changed under us, moving the horizon.
        keepOutside(a: a, q: q)

        // Worldline: dx/dτ = u, with u = γ (u_ref + β^i e_i).
        let dtau = dt * rate
        let before = pos
        if free {
            if dtau > 0.0 {
                t += fall(dtau, a: a, q: q)
                tau += dtau
            }
            drag = Kerr.referenceFrame(pos, a: a, q: q).omega
            keepOutside(a: a, q: q)
            return changed || before != pos
        }
        // RK4 on the worldline, so forced co-rotation keeps its radius.
        let wv = w
        func vel(_ x: V3) -> (V4, Double) {
            let fr = Kerr.referenceFrame(x, a: a, q: q)
            let g = (1.0 + wv[0] * wv[0] + wv[1] * wv[1] + wv[2] * wv[2]).squareRoot()
            // Physical components: u = -U for the timelike leg (T chart); spatial legs are shared.
            var u = V4(g * fr.u[0], -g * fr.u[1], -g * fr.u[2], -g * fr.u[3])
            for i in 0..<3 {
                u[0] -= wv[i] * fr.e[i][0]
                for k in 1..<4 {
                    u[k] += wv[i] * fr.e[i][k]
                }
            }
            return (u, fr.omega)
        }
        func shift(_ x: V3, _ u: V4, _ h: Double) -> V3 { V3(x[0] + h * u[1], x[1] + h * u[2], x[2] + h * u[3]) }
        let (k1, dragNow) = vel(pos)
        let (k2, _) = vel(shift(pos, k1, 0.5 * dtau))
        let (k3, _) = vel(shift(pos, k2, 0.5 * dtau))
        let (k4, _) = vel(shift(pos, k3, dtau))
        var u = V4.zero
        for mu in 0..<4 {
            u[mu] = (k1[mu] + 2.0 * k2[mu] + 2.0 * k3[mu] + k4[mu]) / 6.0
            if !u[mu].isFinite {
                u[mu] = k1[mu] // a trial point fell inside the horizon; fall back to Euler
            }
        }
        pos = shift(pos, u, dtau)
        t += u[0] * dtau
        timeDilation = k1[0]
        drag = dragNow
        tau += dtau

        keepOutside(a: a, q: q)

        return changed || before != pos || w != .zero
    }
}

// MARK: - Readouts for a camera state held elsewhere (physical ingoing Kerr–Schild)

/// The same physics for a camera whose state the app keeps itself, in the *physical*
/// ingoing Kerr–Schild chart (t, x, y, z) of spin a (signed) and charge q, i.e. the metric
/// `Kerr.metric(x, a: a, q: q)` = η + f l⊗l, l = (1, l_i(a)), f = (2r − q²) r²/(r⁴ + a²z²),
/// with t increasing to the future. (This is the Observer's plunge chart with T = −t.)
/// `u` is the future-directed 4-velocity (u^t > 0, g(u, u) = −1); `tetrad` its three
/// orthonormal spatial legs, right-handed, each orthogonal to u.
extension Observer {
    /// Christoffel symbols of the physical ingoing chart.
    @inline(__always) static func ingoingGamma(_ x: V3, a: Double, q: Double) -> Kerr.Gamma {
        Kerr.christoffelS(x, a: a, q: q, sig: 1.0)
    }

    /// Covariant derivative along the worldline, Dv/dτ = dv/dτ + Γ^μ_αβ u^α v^β.
    static func covariantRate(_ gam: Kerr.Gamma, u: V4, v: V4, dvdtau: V4) -> V4 {
        var d = dvdtau
        for mu in 0..<4 {
            var s = 0.0
            for al in 0..<4 where u[al] != 0 {
                for be in 0..<4 {
                    s += gam[mu, al, be] * u[al] * v[be]
                }
            }
            d[mu] += s
        }
        return d
    }

    /// Clock rate against the far-away (Kerr–Schild, equivalently Boyer–Lindquist for
    /// an observer at fixed position) time: dt/dτ = u^t. Static Reissner–Nordström
    /// observer: 1/√(1 − 2/r + q²/r²).
    public static func timeDilation(u: V4) -> Double { u[0] }

    /// Proper (4-)acceleration A^μ = du^μ/dτ + Γ^μ_αβ u^α u^β of a worldline with 4-velocity
    /// u at x, given the rate of change du/dτ of its components along the worldline (for
    /// an app that steps its camera, (u_next − u_prev)/(τ_next − τ_prev), or zero for an
    /// observer held at fixed coordinates in this stationary chart).
    public static func fourAcceleration(x: V3, u: V4, dudtau: V4, a: Double, q: Double = 0) -> V4 {
        covariantRate(ingoingGamma(x, a: a, q: q), u: u, v: u, dvdtau: dudtau)
    }

    /// What the occupant feels: √(g(A, A)), in 1/M (0 in free fall). A static observer in
    /// Reissner–Nordström feels (1/r² − q²/r³)/√(1 − 2/r + q²/r²).
    public static func feltAcceleration(x: V3, u: V4, dudtau: V4, a: Double, q: Double = 0) -> Double {
        let acc = fourAcceleration(x: x, u: u, dudtau: dudtau, a: a, q: q)
        let v = Kerr.dot(Kerr.metric(x, a: a, q: q), acc, acc)
        return v.isFinite ? fmax(v, 0.0).squareRoot() : 0.0
    }

    /// The felt acceleration as a vector in the tetrad's own axes (the direction the
    /// occupant is pushed is its negative).
    public static func feltAccelerationVector(x: V3, u: V4, dudtau: V4, tetrad: [V4], a: Double, q: Double = 0) -> V3 {
        let acc = fourAcceleration(x: x, u: u, dudtau: dudtau, a: a, q: q)
        let g = Kerr.metric(x, a: a, q: q)
        return V3(Kerr.dot(g, acc, tetrad[0]), Kerr.dot(g, acc, tetrad[1]), Kerr.dot(g, acc, tetrad[2]))
    }

    /// Eigenvalues of the tidal tensor E_ij = R_{iαjβ}u^α u^β in the observer's rest
    /// frame, ascending, in 1/M² (negative stretches, positive squeezes). Static
    /// Reissner–Nordström observer: radial −2/r³ + 3q²/r⁴, transverse 1/r³ − q²/r⁴ (twice).
    public static func tidalEigenvalues(x: V3, u: V4, tetrad: [V4], a: Double, q: Double = 0) -> V3 {
        let ev = Kerr.sym3Eigenvalues(Kerr.tidalTensorS(x, u: u, e: tetrad, a: a, q: q, sig: 1.0))
        return allFinite(ev) ? ev : .zero
    }

    /// Angular velocity, in the tetrad's own axes and in rad per M of proper time, at
    /// which gyroscopes carried by the observer turn relative to the tetrad. Gyroscopes
    /// are Fermi–Walker transported, D_F S = DS/dτ − u (A·S) = 0 (parallel transport in
    /// free fall); the tetrad turns relative to them at ω with Ω_ij = e_i · D_F e_j =
    /// e_i · De_j/dτ, ω = (Ω_32, Ω_13, Ω_21), and the gyroscopes at −ω, which is returned.
    /// `dtetrad` is d(e_j)^μ/dτ of the tetrad's components along the worldline (zero for a
    /// tetrad held fixed in this stationary chart by an observer at fixed coordinates).
    /// Example: a static observer far out on the spin axis sees its gyroscopes turn at
    /// ≈ 2a/r³ about +z (Lense–Thirring; Schiff 1960).
    public static func gyroscopePrecession(x: V3, u: V4, tetrad: [V4], dtetrad: [V4], a: Double, q: Double = 0) -> V3 {
        let gam = ingoingGamma(x, a: a, q: q)
        let g = Kerr.metric(x, a: a, q: q)
        let de = (0..<3).map { covariantRate(gam, u: u, v: tetrad[$0], dvdtau: dtetrad[$0]) }
        func om(_ i: Int, _ j: Int) -> Double {
            0.5 * (Kerr.dot(g, tetrad[i], de[j]) - Kerr.dot(g, tetrad[j], de[i]))
        }
        return -V3(om(2, 1), om(0, 2), om(1, 0))
    }

    /// Parallel transport of gyroscope axes (or any vectors) along a free-fall step `dx`
    /// (coordinate differences (dt, dx, dy, dz)) in the physical ingoing chart.
    public static func transportGyroscopes(_ x: V3, dx: V4, axes: inout [V4], a: Double, q: Double = 0) {
        Kerr.transportManyS(x, dx: dx, vs: &axes, a: a, q: q, sig: 1.0)
    }
}
