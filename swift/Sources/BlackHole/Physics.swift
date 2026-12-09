// Everything that is the same for every pixel: the disc's structure, the camera, the free fall, the exposure meter.
// A port of the "Buffer A" half of shadertoy/movement-enabled, in double precision on the CPU.
import Foundation
import Accelerate
import simd
import KerrPhysics

typealias D2 = SIMD2<Double>
typealias D3 = SIMD3<Double>
typealias D4 = SIMD4<Double>   // (t, x, y, z)

// ── fixed settings: edit these and rebuild. Everything else can be changed in the app (see Settings.swift) ──
enum Cfg {
    static let START = 22.0       // starting distance, M
    static let START_TILT = 0.2   // starting height above the disc plane, radians
    static let CRUISE = 0.5, SPRINT = 0.9   // top speeds (the second with Shift), as fractions of the speed of light
    static let EASE = 0.35        // seconds to get up to speed, or stop
    static let RMAX = 70.0        // furthest you can fly, M
    static let FALLSPD = 4.0      // free fall: proper time, M per second at r = 6 M

    // ray steps: × distance to the horizon, and the longest near the disc. Checked against steps 7× finer: 0.1/255 mean error
    static let NSTEP = 0.3, STEPMAX = 3.0

    static let SLEAK = 0.1, TAUP = 0.6, RESC = 240.0   // RESC: where rays count as escaped and farField takes over (in this chart it needs 240 M for a third of a pixel)
}

private var A: Double { cfg.spin }
private var A2: Double { cfg.spin * cfg.spin }
private var Q2: Double { cfg.charge * cfg.charge }
private func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
private func clamp(_ x: Double, _ a: Double, _ b: Double) -> Double { min(max(x, a), b) }

// ─────────────────────────── spacetime ───────────────────────────
func rKS(_ p: D3) -> Double { let q = dot(p, p) - A2; return sqrt(0.5 * (q + sqrt(q * q + 4 * A2 * p.z * p.z))) }

/// prograde circular equatorial orbit: (Ω, u^t, E, L); E = 1e9 where there is none
func kep(_ r: Double) -> D4 {
    let s = r - Q2
    if s <= 0 { return D4(0, 0, 1e9, 0) }
    let sq = sqrt(s), om = sq / (r * r + A * sq), m = 2 * r - Q2, r2 = r * r
    let gtt = -(1 - m / r2), gtp = -A * m / r2, gpp = r2 + A2 + A2 * m / r2
    let den = -(gtt + 2 * gtp * om + gpp * om * om)
    if den <= 0 { return D4(0, 0, 1e9, 0) }
    let ut = 1 / sqrt(den)
    return D4(om, ut, -(gtt + gtp * om) * ut, (gtp + gpp * om) * ut)
}

/// Kerr–Schild metric g = η + f l⊗l, ingoing form, l = (1, K)
private struct Metric {
    var K: D3, f: Double
    init(at C: D3) {
        let r = rKS(C), d = r * r + A2
        K = D3((r * C.x + A * C.y) / d, (r * C.y - A * C.x) / d, C.z / r)
        f = (2 * r - Q2) * r * r / (r * r * r * r + A2 * C.z * C.z)
    }
    func l(_ X: D4) -> Double { X.x + K.x * X.y + K.y * X.z + K.z * X.w }
    func dot(_ X: D4, _ Y: D4) -> Double { -X.x * Y.x + X.y * Y.y + X.z * Y.z + X.w * Y.w + f * l(X) * l(Y) }
    func lower(_ X: D4) -> D4 { let s = f * l(X); return D4(-X.x + s, X.y + s * K.x, X.z + s * K.y, X.w + s * K.z) }
}

private func geoDeriv(_ x: D3, _ p: D3, _ pt: Double) -> (v: D3, a: D3) {
    let r = rKS(x), r2 = r * r, d = r2 + A2, zz = A2 * x.z * x.z / r2, S = r2 + zz
    let k = D3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, x.z / r)
    let f = (2 * r - Q2) / S, s = dot(k, p) - pt
    let ds = D3((p.x * r - p.y * A) / d, (p.y * r + p.x * A) / d, p.z / r)
    let dsr = (p.x * x.x + p.y * x.y) / d - 2 * r / d * (k.x * p.x + k.y * p.y) - p.z * x.z / r2
    let dF = s * s * (2 - 2 * f * (r - zz / r)) / S + 2 * f * s * dsr
    let rX = D3(x.x * r, x.y * r, x.z * d / r) / S
    let az = -2 * s * s * f / S * A2 * x.z / r2
    var a = f * s * ds
    a += 0.5 * dF * rX
    a.z += 0.5 * az
    return (p - f * s * k, a)
}

// ─────────────────────────── the disc ───────────────────────────
// The disc's temperature is the Rust simulator's (KerrPhysics): Page–Thorne flux with a torque at the inner edge (Agol & Krolik 2000),
// plus the light the hole bends back onto the disc (Returning), and inside the innermost stable orbit the plunging gas, which carries
// the edge's temperature in and cools as it expands. The atmosphere's colour correction (Done et al. 2012) makes the spectrum harder
// than the effective temperature: f T_eff, diluted by f⁻⁴. All of it for a charged hole too.
struct Disc {
    static let N = 256            // entries in the radial and the colour tables
    static let BLO = log(300.0), BHI = log(1.0e6)   // colour table's range in ln T
    let RH = Kerr.horizon(a: cfg.spin, q: cfg.charge)
    var RIN = 0.0, EI = 0.0, LI = 0.0, ETA = 0.0, FPEAK = 0.0, TPEAK = 0.0
    /// what the gas supply makes of the flow (nil: the brightness was set by hand); the thin disc starts at RTR, a hot, faint flow inside it
    var state: Accretion.State?
    var RTR = 0.0, MDOT = 0.0
    /// the returning light's flux, in the units of Kerr.diskFlux (nil: none)
    var back: ((Double) -> Double)?
    private var refY = 1.0

    /// The light the hole bends back onto the disc (KerrPhysics Returning: traced on the CPU, a fifth of a second), kept for the
    /// spacetime and disc it was traced for
    private static var returned: (key: [Double], value: Returning)?
    private static let lock = NSLock()
    static func returning() -> Returning? {
        guard cfg.returning else { return nil }
        let key = [cfg.spin, cfg.charge, cfg.edge, cfg.torque]
        lock.lock(); defer { lock.unlock() }
        if let r = returned, r.key == key { return r.value }
        let r = Returning.compute(a: cfg.spin, q: cfg.charge, rOut: cfg.edge, torque: cfg.torque)
        returned = (key, r)
        return r
    }
    var returned: Returning?

    init() {
        let a = cfg.spin, q = cfg.charge, j = cfg.torque
        returned = Disc.returning()
        if let r = returned { let rin = Kerr.isco(a: a, q: q); back = { $0 >= rin ? r.at($0) : 0 } }
        RIN = Kerr.isco(a: a, q: q)
        if cfg.supply > 0 { state = Accretion.state(supply: cfg.supply, mSun: cfg.mass, a: a, q: q, j: j, rOut: cfg.edge) }
        else if cfg.fed.count == 3, cfg.fed[0] > 0, cfg.fed[1] == cfg.mass, cfg.fed[2] == cfg.light {
            // a hot-flow preset (M87*, Sgr A*): its measured feeding, far below ṁ_crit, leaves no thin disc near the hole (Narayan & Yi
            // 1995), so the visible-light view shows none, not a cold disc reaching the ISCO; the radio view keeps its fitted density
            state = Accretion.state(supply: cfg.fed[0] * Accretion.eddingtonRate(mSun: cfg.mass), mSun: cfg.mass, a: a, q: q, j: j, rOut: cfg.edge)
        }
        RTR = state.map { min($0.truncation, 1e6) } ?? RIN; MDOT = state?.mdot ?? 0
        let el = Kerr.circularEL(RIN, a: a, q: q); EI = el.e; LI = el.l; ETA = Kerr.efficiency(a: a, q: q, j: j)
        var peak = 0.0, r = RIN
        while r < max(cfg.edge, 40 * RIN) { peak = max(peak, Kerr.diskFlux(r, a: a, q: q, j: j)); r *= 1.002 }
        FPEAK = peak
        // the peak of the disc's own light sets the scale: what returns heats it beyond that
        TPEAK = Kerr.diskPeakTemperature(a: a, q: q, mSun: cfg.mass, mdotEdd: cfg.light, j: j)
        if cfg.isothermal > 0 && cfg.supply == 0 { TPEAK = cfg.isothermal }   // (fed, it is heated as any disc is)
        TPEAK = clamp(TPEAK, 500, 2e5)   // (what the colour table covers, with room for colour correction and Doppler shifts)
        refY = Disc.blackbody(TPEAK).y
    }
    private func radius(_ i: Int) -> Double { let u = Double(i) / Double(Disc.N - 1); return RH + (cfg.edge - RH) * u * u }
    private func flux(_ r: Double) -> Double { Kerr.diskFlux(r, a: cfg.spin, q: cfg.charge, j: cfg.torque) + (back?(r) ?? 0) }
    /// effective temperature, K, from the horizon out
    func teff(_ r: Double) -> Double {
        if r < RTR * 0.999 && RTR > RIN * 1.0001 { return 0 }   // a hot flow: what little it radiates, it radiates in the radio and X-rays
        if cfg.isothermal > 0 && cfg.supply == 0 { return r >= RIN ? cfg.isothermal : cfg.isothermal * Kerr.plungeTemperature(r, a: cfg.spin, q: cfg.charge) }   // (one temperature: Gargantua's)
        if r >= RIN { return TPEAK * pow(max(flux(r), 0) / FPEAK, 0.25) }
        let edge = TPEAK * pow(max(flux(RIN * 1.0001), 0) / FPEAK, 0.25)
        return edge * Kerr.plungeTemperature(r, a: cfg.spin, q: cfg.charge)
    }
    /// colour temperature over effective, f
    func fcol(_ T: Double) -> Double { cfg.fcol > 0 ? cfg.fcol : Spectrum.colourCorrection(T) }
    /// returning light's share of the peak (1 when there is none): how much hotter it makes the hottest ring
    var boost: Double { back == nil ? 1 : pow((0..<400).map { flux(RIN * pow(40, Double($0) / 399)) }.max()! / FPEAK, 0.25) }

    // tables for the GPU: (colour temperature, dilution f⁻⁴) against radius, and ln XYZ against ln T
    var radialTable: [Float] { (0..<Disc.N).flatMap { i -> [Float] in let T = teff(radius(i)), f = fcol(T); return [Float(f * T), Float(pow(f, -4))] } }
    /// CIE 1931 XYZ of a blackbody (Planck's law × colour matching functions at 10 wavelengths)
    static let lam = [0.395, 0.427, 0.459, 0.491, 0.523, 0.555, 0.587, 0.619, 0.651, 0.683]   // µm
    static let cmfW: [D3] = [D3(0.00015, 0.00003, 0.00112), D3(0.00746, 0.00027, 0.03741), D3(0.00925, 0.00170, 0.05410),
                             D3(0.00086, 0.00709, 0.01412), D3(0.00299, 0.02445, 0.00225), D3(0.01655, 0.03194, 0.00018),
                             D3(0.03191, 0.02555, 0.00001), D3(0.02789, 0.01235, 0.0), D3(0.00864, 0.00335, 0.0), D3(0.00092, 0.00049, 0.0)]
    static func blackbody(_ T: Double) -> D3 {
        var s = D3()
        for i in 0..<10 { let l: Double = lam[i], l5: Double = l * l * l * l * l, e: Double = exp(min(14387.77 / (l * T), 80)) - 1; s += cmfW[i] / (l5 * e) }
        return s
    }
    /// The same units for light with I_λ = 1/λ (cgs, λ in cm), as a jet's is (KerrPhysics Jet): blackbody() is B_λ / 2hc² with λ in µm,
    /// 2hc² = 1.191×10⁻⁵ erg cm² s⁻¹, so B_λ (cgs) = 1.191×10¹⁵ blackbody(). In a band k times the visible's frequency, a ν^−1
    /// spectrum shown as the blackbodies are (I(kν)/k³) is k⁴ fainter.
    var perInverseLambda: D3 {
        var s = D3()
        for i in 0..<10 { s += Disc.cmfW[i] * (1e4 / Disc.lam[i]) }
        return s / (1.191e15 * refY * pow(cfg.band, 4))
    }

    // tint: above some 5000 K everything looks blue-white. Then the hottest gas is shown as 7500 K would look, and cooler gas
    // redder to match, as telescopes' pictures do. Only the hue changes, never the brightness.
    func colourTable(tint: Double) -> [SIMD4<Float>] {
        let hot = clamp((TPEAK - 5000) / 5000, 0, 1) * tint
        return (0..<Disc.N).map {
            let T = exp(mix(Disc.BLO, Disc.BHI, Double($0) / Double(Disc.N - 1))), like = clamp(7500 * pow(T / TPEAK, 1.5), 1500, 20000)
            var c = Disc.blackbody(T / cfg.band) / refY   // (seen in a band k times the visible's frequency: as T/k looks to the eye)
            if hot > 0 { let k = Disc.blackbody(exp(mix(log(T), log(like), hot))); c = k * (c.y / k.y) }
            return SIMD4(Float(log(max(c.x, 1e-30))), Float(log(max(c.y, 1e-30))), Float(log(max(c.z, 1e-30))), 0)
        }
    }
}

// ─────────────────────────── the camera ───────────────────────────
/// eF, eB, eU: the observer's frame aimed at the hole (forward, right, up); vF, vR, vU: where the camera looks, in that frame
struct Cam {
    var C = D3(), K = D3(), f = 0.0
    var uo = D4(), eF = D4(), eB = D4(), eU = D4()
    var vF = D3(), vR = D3(), vU = D3()
    var us = 0.0, az = 0.0, dist = 0.0, tilt = 0.0, fall = false
    var slow = 0.0                // how many seconds pass far away for each one here (0 inside the horizon)

    func dir(_ n: D3) -> D4 { n.x * eF + n.y * eB + n.z * eU }
}

struct Input { var fwd = 0.0, side = 0.0, yaw = 0.0, pitch = 0.0, drag = D2(), boost = false, fall = false, reset = false, sling = false }

struct Flight: Equatable {
    enum Mode { case free, falling, stopped }
    var P = D3(), yaw = 0.0, pitch = 0.0, mode = Mode.free
    var beta = D3()               // by hand: velocity / c, along world axes
    var p = D3(), pt = 0.0        // falling: the camera's momentum per unit mass
    var sling = false             // falling past the hole rather than into it
    var ship = 0.0, home = 0.0    // falling: time since letting go, on board and far away, M

    init(dist: Double = Cfg.START, tilt: Double = Cfg.START_TILT) {
        P = dist * D3(cos(tilt), 0, sin(tilt)); yaw = .pi; pitch = -tilt
    }

    private static func look(_ yaw: Double, _ pitch: Double) -> D3 { D3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)) }
    private static func rotZ(_ a: Double) -> double3x3 { double3x3(D3(cos(a), sin(a), 0), D3(-sin(a), cos(a), 0), D3(0, 0, 1)) }
    private static func v4(_ t: Double, _ v: D3) -> D4 { D4(t, v.x, v.y, v.z) }

    /// moved: how much of the motion the view shows (1 = all of it)
    func camera(moved: Double = prefs.aberration) -> Cam {
        var cm = Cam(); let fw: D3
        cm.fall = mode != .free
        if !cm.fall {
            // by hand: at Boyer–Lindquist (dist, π/2 − tilt, φ = 0); the scene is drawn rotated by az instead
            let l = length(P)
            cm.dist = l; cm.tilt = asin(clamp(P.z / l, -0.9998, 0.9998)); cm.az = atan2(P.y, P.x)
            cm.C = D3(cm.dist * cos(cm.tilt), A * cos(cm.tilt), cm.dist * sin(cm.tilt))
            fw = D3(-cos(cm.tilt), 0, -sin(cm.tilt))
        } else {
            cm.C = P
            let r = rKS(P), d = r * r + A2
            cm.dist = r; cm.tilt = asin(clamp(P.z / r, -1, 1))
            fw = -normalize(D3((P.x * r + P.y * A) / d, (P.y * r - P.x * A) / d, P.z / r))
        }
        var rt = cross(fw, D3(0, 0, 1)); rt = dot(rt, rt) > 1e-12 ? normalize(rt) : D3(0, 1, 0)
        let up = cross(rt, fw), C = cm.C
        cm.us = tan(cfg.fov * .pi / 360) * (1 + 0.6 * clamp((9 - cm.dist) / 6, 0, 1))
        let g = Metric(at: C); cm.K = g.K; cm.f = g.f

        // Gram–Schmidt the aim directions against the observer e0
        func tetrad(_ e0: D4, _ aim: D4, _ upw: D4, _ right: D4) {
            func unit(_ X: D4) -> D4 { X / sqrt(g.dot(X, X)) }
            var a = aim; a += g.dot(a, e0) * e0; a = unit(a)
            var u = upw; u += g.dot(u, e0) * e0; u -= g.dot(u, a) * a; u = unit(u)
            var b = right; b += g.dot(b, e0) * e0; b -= g.dot(b, a) * a; b -= g.dot(b, u) * u; b = unit(b)
            cm.eF = a; cm.eU = u; cm.eB = b
        }
        let D = Flight.look(yaw, pitch), flip = D3(1, -1, 1)
        if !cm.fall {
            // at rest, a zero-angular-momentum observer
            let T = D4(1, 0, 0, 0), Pv = D4(0, -C.y, C.x, 0)
            let U0 = T - g.dot(T, Pv) / g.dot(Pv, Pv) * Pv, e0 = U0 / sqrt(-g.dot(U0, U0))
            let r = rKS(C), d = r * r + A2, st = cos(cm.tilt), cot = tan(cm.tilt), DL = r * r - 2 * r + A2 + Q2
            let dth = D3(C.x * cot, C.y * cot, -r * st), dphi = D3(-C.y, C.x, 0)
            let ko = D3((r * C.x - A * C.y) / d, (r * C.y + A * C.x) / d, C.z / r)
            let Mi = double3x3(ko, dth, dphi).inverse
            let rOut = Flight.v4(2 * (2 * r - Q2) / DL, g.K + 2 * A / DL * dphi)
            func aim(_ v: D3) -> D4 { let c = Mi * v; return c.x * rOut + Flight.v4(0, c.y * dth + c.z * dphi) }
            tetrad(e0, aim(fw), aim(up), aim(rt))
            cm.uo = e0; cm.slow = Flight.slowdown(cm, e0)
            // the look direction is fixed in the world
            let toH = double3x3(fw, -rt, up).transpose * Flight.rotZ(-cm.az), Rw = normalize(cross(D, D3(0, 0, 1)))
            cm.vF = toH * D * flip; cm.vR = toH * Rw * flip; cm.vU = toH * cross(Rw, D) * flip
            // moving: a Lorentz boost of the whole frame, which brings aberration, Doppler shift and beaming with it
            let v = tanh(moved * atanh(min(length(beta), 0.999)))
            if v > 0 {
                let n = cm.dir(toH * normalize(beta) * flip), gam = 1 / sqrt(1 - v * v)
                func boost(_ e: D4) -> D4 { let c = g.dot(e, n); return e + c * ((gam - 1) * n + gam * v * e0) }
                cm.uo = gam * (e0 + v * n)
                (cm.eF, cm.eB, cm.eU) = (boost(cm.eF), boost(cm.eB), boost(cm.eU))
                if moved == 1 { cm.slow = Flight.slowdown(cm, cm.uo) } else { cm.slow = camera(moved: 1).slow }
            }
        } else {
            // in free fall the observer is whatever the geodesic says
            let s = dot(g.K, p) - pt
            var e0 = Flight.v4(-pt + g.f * s, p - g.f * s * g.K)
            e0 /= sqrt(max(-g.dot(e0, e0), 1e-12))
            cm.slow = Flight.slowdown(cm, e0)
            // less (or more) motion than there is: seen by someone moving that much next to an observer at rest, as long as there can be one
            let RH = 1 + sqrt(max(0, 1 - A2 - Q2)), out = clamp((rKS(C) - RH - 0.2) / 1.5, 0, 1), k = mix(1, moved, out * out * (3 - 2 * out))
            if abs(k - 1) > 1e-6 {
                let T = D4(1, 0, 0, 0), Pv = D4(0, -C.y, C.x, 0), U0 = T - g.dot(T, Pv) / max(g.dot(Pv, Pv), 1e-9) * Pv, Z = U0 / sqrt(max(-g.dot(U0, U0), 1e-9))
                let gam = max(-g.dot(e0, Z), 1), w = e0 - gam * Z, l = sqrt(max(g.dot(w, w), 0)), eta = k * asinh(l)
                if l > 1e-6 { e0 = cosh(eta) * Z + sinh(eta) / l * w }
            }
            tetrad(e0, Flight.v4(0, fw), Flight.v4(0, up), Flight.v4(0, rt))
            cm.uo = e0
            var D = D                                  // the look direction is held relative to the hole
            if sling {                                 // … or to where it appears to be, which motion shifts: where light straight from it comes in
                let T = D4(1, 0, 0, 0), Pv = D4(0, -C.y, C.x, 0)
                var Z = T - g.dot(T, Pv) / max(g.dot(Pv, Pv), 1e-9) * Pv; Z /= sqrt(max(-g.dot(Z, Z), 1e-9))
                var o = Flight.v4(0, -fw); o += g.dot(o, Z) * Z; o /= sqrt(g.dot(o, o))
                let k = Z + o, h = -normalize(D3(g.dot(k, cm.eF), -g.dot(k, cm.eB), g.dot(k, cm.eU)))
                D = Flight.look(atan2(h.y, h.x) + yaw, clamp(asin(h.z) + pitch, -1.5, 1.5))
            }
            let R = normalize(cross(D, D3(0, 0, 1)))
            cm.vF = D * flip; cm.vR = R * flip; cm.vU = cross(R, D) * flip
        }
        return cm
    }

    /// far-away time (Boyer–Lindquist) per unit of the observer's own
    private static func slowdown(_ cm: Cam, _ u: D4) -> Double {
        let C = cm.C, r = rKS(C), D = r * r - 2 * r + A2 + Q2
        if D < 1e-3 || r < 1 { return 0 }
        let dr = r * (r * r * (C.x * u.y + C.y * u.z + C.z * u.w) + A2 * C.z * u.w / r * r) / (r * r * r * r + A2 * C.z * C.z)
        return u.x - (2 * r - Q2) / D * dr
    }

    /// The Endurance's manoeuvre: a free fall from far away, over the top of the disc, close round the hole and out again.
    /// A small disc: it crosses the disc's plane outside the gas, so nothing blocks the view. A big one (past ~42 M) can't be
    /// gone round and still come close: any orbit crosses the plane within twice its closest approach, so it passes ~25 M from the
    /// hole and goes through the thin disc on the way in and out. It starts far enough out to see the whole disc (1.3 × its edge).
    static func slingshot(_ disc: Disc) -> Flight {
        let near = min(0.66 * cfg.edge + 3, 25), from = max(45, 2.2 * near, 1.3 * cfg.edge), up = 0.85   // closest approach, start, steepness
        let c = 2 * near / from - 1, s = -sqrt(1 - c * c), turn = 1.5 * .pi / near   // a parabola, as Newton would have it, aimed to allow for how much further relativity turns it
        let a1 = D3(cos(up), 0, sin(up)), a2 = D3(0, 1, 0), e1 = cos(turn) * a1 - sin(turn) * a2, e2 = cos(turn) * a2 + sin(turn) * a1
        var f = Flight()
        f.P = from * (c * e1 + s * e2)
        let n = normalize(f.P), t = -s * e1 + c * e2, across = sqrt(2 * near) / from
        f.beta = -sqrt(max(2 / from - across * across, 0)) * n + across * t
        var k = Input(); k.fall = true
        f.step(0, k, disc)
        f.yaw = 0; f.pitch = 0; f.sling = true   // look at the hole all the way
        return f
    }

    private static func ramp(_ r: Double) -> Double { let x = clamp((r - 50) / 50, 0, 1); return x * x * (3 - 2 * x) }

    mutating func step(_ dtIn: Double, _ k: Input, _ disc: Disc) {
        if k.reset { self = Flight(); return }
        if k.sling { self = Flight.slingshot(disc); return }
        let dt = clamp(dtIn, 0, 0.1), boost = k.boost ? 4.0 : 1.0
        yaw = remainder(yaw + prefs.turn * dt * k.yaw + k.drag.x, 2 * .pi)
        pitch = clamp(pitch + 0.75 * prefs.turn * dt * k.pitch + k.drag.y, -1.45, 1.45)
        switch mode {
        case .free where k.fall:
            // let go: free fall from here, starting with the velocity the camera had, still looking the same way
            let cm = camera(moved: 1), pl = Metric(at: cm.C).lower(cm.uo), rz = Flight.rotZ(cm.az)
            let n = cm.dir(cm.vF), nr = Flight.v4(n.x, rz * D3(n.y, n.z, n.w))
            beta = D3(); ship = 0; home = 0; sling = false; P = rz * cm.C; p = rz * D3(pl.y, pl.z, pl.w); pt = pl.x; mode = .falling
            let c = camera(), g = Metric(at: c.C)
            let h = normalize(D3(g.dot(nr, c.eF), -g.dot(nr, c.eB), g.dot(nr, c.eU)))
            yaw = atan2(h.y, h.x); pitch = asin(clamp(h.z, -1, 1))
        case .free:
            // ease towards the speed asked for: slower near the hole, so it stays controllable there
            let D = Flight.look(yaw, pitch), R = normalize(cross(D, D3(0, 0, 1))), want = k.fwd * D + k.side * R
            let r = length(P), top = min(k.boost ? Cfg.SPRINT : Cfg.CRUISE, 0.1 * boost * (r - disc.RH))
            let goal = length(want) > 0 ? top * normalize(want) : D3()
            beta += (goal - beta) * (1 - exp(-dt / Cfg.EASE))
            if length(beta) < 0.002 { beta = D3(); if length(want) == 0 { return } }
            // local speed to coordinate speed: light itself slows to a crawl near the horizon, seen from far away
            let n = P / r, lapse = sqrt(max(r * r - 2 * r + A2 + Q2, 0)) / r, vr = dot(beta, n)
            P += dt * prefs.fly * lapse * (beta - vr * n + lapse * vr * n)
            let r1 = length(P), lim = clamp(r1, disc.RH + 0.6, max(Cfg.RMAX, 1.6 * cfg.edge + 20, r))   // (a telescope's view starts far out: it can come in, not go further)
            if lim != r1 { P *= lim / r1; beta -= dot(beta, P / lim) * P / lim }   // up against the limit
        case .falling:
            let r = rKS(P), s = clamp((r - disc.RH + 0.3) / 0.8, 0, 1)
            var rate = (sling ? 1.8 : 1) * Cfg.FALLSPD * clamp(pow(r / 6, 1.5), 0.02, 1.5) * mix(0.3, 1, s * s * (3 - 2 * s))   // proper time, M a second
            // far out (a slingshot round a big disc starts 1000s of M away), time runs faster: about 3 s for each halving of r, the
            // free fall's own time there being ∝ r^1.5. Inside 50 M, the pace is as it always was.
            if sling { rate = max(rate, pow(r, 1.5) / (3 * 2.0.squareRoot()) * Flight.ramp(r)) }
            // inside the gas (within 4 scale heights of the plane, the most it can be, out to the edge), all there is to see is its
            // glow: time runs 8× faster through it, so going through the disc takes about half a second, not 5
            if sling && r < cfg.edge {
                let band = 4 * cfg.height * r, x = clamp((abs(P.z) - 0.8 * band) / (0.5 * band), 0, 1)
                rate *= 1 + 7 * (1 - x * x * (3 - 2 * x))
            }
            let h = dt * boost * rate / 24
            for _ in 0..<24 {
                let a = geoDeriv(P, p, pt), b = geoDeriv(P + 0.5 * h * a.v, p + 0.5 * h * a.a, pt)
                let c = geoDeriv(P + 0.5 * h * b.v, p + 0.5 * h * b.a, pt), d = geoDeriv(P + h * c.v, p + h * c.a, pt)
                let dv: D3 = a.v + 2 * b.v + 2 * c.v + d.v, da: D3 = a.a + 2 * b.a + 2 * c.a + d.a
                P += (h / 6) * dv; p += (h / 6) * da
            }
            ship += 24 * h; home += 24 * h * camera(moved: 1).slow
            if sling && length(P) > 50 && dot(P, geoDeriv(P, p, pt).v) > 0 {   // out again: hand over the controls
                let v = geoDeriv(P, p, pt).v, n = normalize(P)
                var f = Flight(); f.P = P; f.beta = v
                let look = -n; f.yaw = atan2(look.y, look.x); f.pitch = asin(look.z)
                self = f; return
            }
            // stop just short of the inner horizon, where the solution itself stops being trustworthy
            if rKS(P) < 1 - sqrt(max(0, 1 - A2 - Q2)) + 0.1 { mode = .stopped }
        case .stopped: break
        }
    }
}

// ─────────────────────────── turbulence ───────────────────────────
/// The finest turbulence, below what the gas map holds: a periodic Gaussian random field, unit variance, with a Kolmogorov spectrum cut
/// off above a few eddies (the map has those), eddies ~4 cells across. Big enough not to repeat where it would show: one repeat is a
/// whole orbit round, 8 H out and 2 H up. Made by filtering white noise in k-space, with Accelerate's FFTs.
enum FineField {
    static let NX = 512, NY = 256, NZ = 128, CORR = 4.0

    /// Writes the field into `out` as bytes (±4σ), and returns how much of its variance is left at each mip level. Works in memory
    /// mapped for the purpose (2 × 64 MB), handed straight back once done: freed the usual way, it would stay on hand for good.
    static func make(into out: UnsafeMutablePointer<Int8>) -> [Double] {
        let n = NX * NY * NZ, bytes = n * MemoryLayout<Float>.size
        func scratch() -> UnsafeMutablePointer<Float> { mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)!.assumingMemoryBound(to: Float.self) }   // (zeroed)
        let re = scratch(), im = scratch()
        defer { munmap(re, bytes); munmap(im, bytes) }
        fill(re, im); transform(re, im)
        var ss: Float = 0; vDSP_svesq(re, 1, &ss, vDSP_Length(n))
        var sd: Float = 1 / sqrt(ss / Float(n)); vDSP_vsmul(re, 1, &sd, re, 1, vDSP_Length(n))
        for i in 0..<n { out[i] = Int8(max(-127, min(127, (re[i] * 127 / 4).rounded()))) }   // (±4σ)
        return variance(UnsafeBufferPointer(start: re, count: n))
    }
    private static func k(_ i: Int, _ m: Int) -> Double { Double(i < m / 2 ? i : i - m) * 2 * Double.pi / Double(m) }
    private static func fill(_ rp: UnsafeMutablePointer<Float>, _ ip: UnsafeMutablePointer<Float>) {
        let L: Double = CORR / 0.747
        DispatchQueue.concurrentPerform(iterations: NZ) { (z: Int) -> Void in
            var seed: UInt64 = (UInt64(z + 1) &* 0x9E3779B97F4A7C15) ^ 0xD1B54A32D192ED03
            func rnd() -> Double { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return (Double(seed >> 11) + 0.5) / 9007199254740992 }
            let kz = k(z, NZ)
            for y in 0..<NY {
                let ky = k(y, NY)
                for x in 0..<NX {
                    let kx = k(x, NX), k2: Double = kx * kx + ky * ky + kz * kz, i = (z * NY + y) * NX + x
                    let u1 = rnd(), u2 = rnd()
                    if k2 == 0 { continue }
                    let big: Double = 4 * L * L * k2, kol: Double = pow(1 + k2 * L * L, -11.0 / 12), pass: Double = big / (1 + big)   // (the high-pass leaves the big eddies to the map)
                    let a: Double = kol * pass * sqrt(-2 * log(u1)), t: Double = 2 * Double.pi * u2
                    rp[i] = Float(a * cos(t)); ip[i] = Float(a * sin(t))
                }
            }
        }
    }
    private static func transform(_ rp: UnsafeMutablePointer<Float>, _ ip: UnsafeMutablePointer<Float>) {   // 1D transforms along each axis
        let axes: [(Int, Int, Int)] = [(NX, 1, NY * NZ), (NY, NX, NX * NZ), (NZ, NX * NY, NX * NY)]
        for (len, step, lines) in axes {
            let log2n = vDSP_Length(log2(Double(len)))
            DispatchQueue.concurrentPerform(iterations: 16) { (part: Int) -> Void in
                let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
                defer { vDSP_destroy_fftsetup(setup) }
                var line = part
                while line < lines {
                    let start: Int
                    if step == 1 { start = line * len } else if step == NX { start = (line / NX) * NX * NY + line % NX } else { start = line }
                    var sc = DSPSplitComplex(realp: rp + start, imagp: ip + start)
                    vDSP_fft_zip(setup, &sc, vDSP_Stride(step), log2n, FFTDirection(FFT_FORWARD))
                    line += 16
                }
            }
        }
    }
    /// how much of the variance is left at each mip level
    static func variance(_ f0: UnsafeBufferPointer<Float>) -> [Double] {
        var f: [Float] = [], (nx, ny, nz) = (NX, NY, NZ), out: [Double] = []
        do {   // (the first level straight from the field, not a copy of it)
            out.append(f0.reduce(0.0) { $0 + Double($1 * $1) } / Double(f0.count))
            let (hx, hy, hz) = (max(nx / 2, 1), max(ny / 2, 1), max(nz / 2, 1)); var g = [Float](repeating: 0, count: hx * hy * hz)
            let w = Float(hx * hy * hz) / Float(nx * ny * nz)
            for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { g[((z * hz / nz) * hy + y * hy / ny) * hx + x * hx / nx] += f0[(z * ny + y) * nx + x] * w } } }
            f = g; (nx, ny, nz) = (hx, hy, hz)
        }
        while out.count < 8 {
            out.append(f.reduce(0.0) { $0 + Double($1 * $1) } / Double(f.count))
            let (hx, hy, hz) = (max(nx / 2, 1), max(ny / 2, 1), max(nz / 2, 1)); var g = [Float](repeating: 0, count: hx * hy * hz)
            let w = Float(hx * hy * hz) / Float(nx * ny * nz)
            for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { g[((z * hz / nz) * hy + y * hy / ny) * hx + x * hx / nx] += f[(z * ny + y) * nx + x] * w } } }
            f = g; (nx, ny, nz) = (hx, hy, hz)
        }
        return out
    }
}

/// A periodic Gaussian random field, unit variance, with the von Kármán spectrum of turbulence (Kolmogorov at small scales)
/// and a correlation length of CORR cells: the raw material of the gas's clumps. Made by filtering white noise in k-space.
enum Clouds {
    static let N = 128, CORR = 8.0

    /// The field as bytes (±4σ), and how much of its variance is left at each mip level. Works in memory mapped for the purpose,
    /// handed straight back once done: freed the usual way, it would stay on hand for good.
    static func make() -> (bytes: [Int8], variance: [Double]) {
        let n = N, L = CORR / 0.747, count = n * n * n, size = count * MemoryLayout<Double>.size
        func scratch() -> UnsafeMutableBufferPointer<Double> { UnsafeMutableBufferPointer(start: mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)!.assumingMemoryBound(to: Double.self), count: count) }   // (zeroed)
        var re = scratch(), im = scratch(), seed: UInt64 = 0x9E3779B97F4A7C15
        defer { munmap(re.baseAddress, size); munmap(im.baseAddress, size) }
        func rnd() -> Double { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return (Double(seed >> 11) + 0.5) / 9007199254740992 }
        for z in 0..<n { for y in 0..<n { for x in 0..<n {
            func k(_ i: Int) -> Double { Double(i < n / 2 ? i : i - n) * 2 * .pi / Double(n) }
            let k2 = k(x) * k(x) + k(y) * k(y) + k(z) * k(z)
            if k2 == 0 { continue }
            let a = pow(1 + k2 * L * L, -11.0 / 12) * sqrt(-2 * log(rnd())), t = 2 * .pi * rnd(), i = (z * n + y) * n + x
            re[i] = a * cos(t); im[i] = a * sin(t)
        } } }
        for s in [1, n, n * n] { for i in 0..<count where (i / s) % n == 0 { fft(re.baseAddress! + i, im.baseAddress! + i, s) } }
        let sd = sqrt(re.reduce(0) { $0 + $1 * $1 } / Double(count))
        let f = UnsafeMutableBufferPointer(start: im.baseAddress!.withMemoryRebound(to: Float.self, capacity: count) { $0 }, count: count)   // (in the imaginary part's place: done with)
        for i in 0..<count { f[i] = Float(re[i] / sd) }
        return (f.map { Int8(max(-127, min(127, ($0 * 127 / 4).rounded()))) }, variance(UnsafeBufferPointer(f)))   // (±4σ)
    }
    private static let tw: [(Double, Double)] = (0..<N / 2).map { (cos(2 * .pi * Double($0) / Double(N)), sin(2 * .pi * Double($0) / Double(N))) }
    private static func fft(_ r: UnsafeMutablePointer<Double>, _ m: UnsafeMutablePointer<Double>, _ s: Int) {
        var j = 0
        for i in 1..<N {
            var b = N >> 1
            while j & b != 0 { j ^= b; b >>= 1 }
            j |= b
            if i < j { swap(&r[i * s], &r[j * s]); swap(&m[i * s], &m[j * s]) }
        }
        tw.withUnsafeBufferPointer { w in
            var len = 2
            while len <= N {
                for a in stride(from: 0, to: N, by: len) { for k in 0..<len / 2 {
                    let (c, d) = w[k * (N / len)], p = (a + k) * s, q = p + len / 2 * s
                    let x = r[q] * c - m[q] * d, y = r[q] * d + m[q] * c
                    r[q] = r[p] - x; m[q] = m[p] - y; r[p] += x; m[p] += y
                } }
                len *= 2
            }
        }
    }
    /// how much of the variance is left at each mip level
    static func variance(_ f0: UnsafeBufferPointer<Float>) -> [Double] {
        var f: [Float] = [], n = N, out: [Double] = []
        while true {
            let first = out.isEmpty, level = f   // (the first level is read straight from f0)
            func at(_ i: Int) -> Float { first ? f0[i] : level[i] }
            out.append((0..<n * n * n).reduce(0.0) { $0 + Double(at($1) * at($1)) } / Double(n * n * n))
            if n == 1 { return out }
            let h = n / 2; var g = [Float](repeating: 0, count: h * h * h)
            for z in 0..<n { for y in 0..<n { for x in 0..<n { g[((z / 2) * h + y / 2) * h + x / 2] += at((z * n + y) * n + x) / 8 } } }
            f = g; n = h
        }
    }
}
