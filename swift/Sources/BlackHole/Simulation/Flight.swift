// The camera: where it is and how it moves, flying by hand or falling freely along a geodesic, and the observer's frame there.
import Foundation
import simd
import KerrPhysics

// Shorthands for the hole in effect, as the formulas write them
private var A: Double { settings.spin }
private var A2: Double { settings.spin * settings.spin }
private var Q2: Double { settings.charge * settings.charge }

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
    var chart = 0.0               // … and in the chart's own time (Kerr–Schild), which runs on smoothly across the horizon

    init(dist: Double = Tuning.startDistance, tilt: Double = Tuning.startTilt) {
        P = dist * D3(cos(tilt), 0, sin(tilt))
        yaw = .pi
        pitch = -tilt
    }

    init(at place: D3, yaw: Double, pitch: Double) {
        P = place
        self.yaw = yaw
        self.pitch = pitch
    }

    /// Where the app's camera starts the first time, and where R takes it back to
    static let opening = Flight(dist: 50, tilt: 0.025)

    private static func look(_ yaw: Double, _ pitch: Double) -> D3 { D3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)) }
    private static func rotZ(_ a: Double) -> double3x3 { double3x3(D3(cos(a), sin(a), 0), D3(-sin(a), cos(a), 0), D3(0, 0, 1)) }
    private static func v4(_ t: Double, _ v: D3) -> D4 { D4(t, v.x, v.y, v.z) }

    /// moved: how much of the motion the view shows (1 = all of it)
    func camera(moved: Double = preferences.aberration) -> Cam {
        var cm = Cam()
        let fw: D3

        cm.fall = mode != .free

        if !cm.fall {
            // by hand: at Boyer–Lindquist (dist, π/2 − tilt, φ = 0); the scene is drawn rotated by az instead
            let l = length(P)

            cm.dist = l
            cm.tilt = asin(clamp(P.z / l, -0.9998, 0.9998))
            cm.az = atan2(P.y, P.x)
            cm.C = D3(cm.dist * cos(cm.tilt), A * cos(cm.tilt), cm.dist * sin(cm.tilt))
            fw = D3(-cos(cm.tilt), 0, -sin(cm.tilt))
        } else {
            cm.C = P
            let r = rKS(P), d = r * r + A2

            cm.dist = r
            cm.tilt = asin(clamp(P.z / r, -1, 1))
            fw = -normalize(D3((P.x * r + P.y * A) / d, (P.y * r - P.x * A) / d, P.z / r))
        }

        var rt = cross(fw, D3(0, 0, 1))
        rt = dot(rt, rt) > 1e-12 ? normalize(rt) : D3(0, 1, 0)
        let up = cross(rt, fw), C = cm.C

        cm.us = tan(settings.fov * .pi / 360) * (1 + 0.6 * clamp((9 - cm.dist) / 6, 0, 1))
        let g = Metric(at: C)

        cm.K = g.K
        cm.f = g.f

        // Gram–Schmidt the aim directions against the observer e0
        func tetrad(_ e0: D4, _ aim: D4, _ upw: D4, _ right: D4) {
            func unit(_ X: D4) -> D4 { X / sqrt(g.dot(X, X)) }

            var a = aim

            a += g.dot(a, e0) * e0
            a = unit(a)

            var u = upw

            u += g.dot(u, e0) * e0
            u -= g.dot(u, a) * a
            u = unit(u)

            var b = right

            b += g.dot(b, e0) * e0
            b -= g.dot(b, a) * a
            b -= g.dot(b, u) * u
            b = unit(b)

            cm.eF = a
            cm.eU = u
            cm.eB = b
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

            func aim(_ v: D3) -> D4 {
                let c = Mi * v
                return c.x * rOut + Flight.v4(0, c.y * dth + c.z * dphi)
            }

            tetrad(e0, aim(fw), aim(up), aim(rt))
            cm.uo = e0
            cm.slow = Flight.slowdown(cm, e0)

            // the look direction is fixed in the world
            let toH = double3x3(fw, -rt, up).transpose * Flight.rotZ(-cm.az), Rw = normalize(cross(D, D3(0, 0, 1)))

            cm.vF = toH * D * flip
            cm.vR = toH * Rw * flip
            cm.vU = toH * cross(Rw, D) * flip

            // moving: a Lorentz boost of the whole frame, which brings aberration, Doppler shift and beaming with it
            let v = tanh(moved * atanh(min(length(beta), 0.999)))

            if v > 0 {
                let n = cm.dir(toH * normalize(beta) * flip), gam = 1 / sqrt(1 - v * v)

                func boost(_ e: D4) -> D4 {
                    let c = g.dot(e, n)
                    return e + c * ((gam - 1) * n + gam * v * e0)
                }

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
                var Z = T - g.dot(T, Pv) / max(g.dot(Pv, Pv), 1e-9) * Pv

                Z /= sqrt(max(-g.dot(Z, Z), 1e-9))
                var o = Flight.v4(0, -fw)

                o += g.dot(o, Z) * Z
                o /= sqrt(g.dot(o, o))

                let k = Z + o, h = -normalize(D3(g.dot(k, cm.eF), -g.dot(k, cm.eB), g.dot(k, cm.eU)))

                D = Flight.look(atan2(h.y, h.x) + yaw, clamp(asin(h.z) + pitch, -1.5, 1.5))
            }

            let R = normalize(cross(D, D3(0, 0, 1)))

            cm.vF = D * flip
            cm.vR = R * flip
            cm.vU = cross(R, D) * flip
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
        let near = min(0.66 * settings.edge + 3, 25), from = max(45, 2.2 * near, 1.3 * settings.edge), up = 0.85   // closest approach, start, steepness
        let c = 2 * near / from - 1, s = -sqrt(1 - c * c), turn = 1.5 * .pi / near   // a parabola, as Newton would have it, aimed to allow for how much further relativity turns it
        let a1 = D3(cos(up), 0, sin(up)), a2 = D3(0, 1, 0), e1 = cos(turn) * a1 - sin(turn) * a2, e2 = cos(turn) * a2 + sin(turn) * a1
        var f = Flight()

        f.P = from * (c * e1 + s * e2)
        let n = normalize(f.P), t = -s * e1 + c * e2, across = sqrt(2 * near) / from
        f.beta = -sqrt(max(2 / from - across * across, 0)) * n + across * t
        var k = Input()

        k.fall = true

        f.step(0, k, disc)

        // look at the hole all the way
        f.yaw = 0
        f.pitch = 0
        f.sling = true
        return f
    }

    private static func ramp(_ r: Double) -> Double {
        let x = clamp((r - 50) / 50, 0, 1)
        return x * x * (3 - 2 * x)
    }

    mutating func step(_ dtIn: Double, _ k: Input, _ disc: Disc) {
        if k.reset {
            self = .opening
            return
        }

        if k.sling {
            self = Flight.slingshot(disc)
            return
        }

        let dt = clamp(dtIn, 0, 0.1), boost = k.boost ? 4.0 : 1.0

        yaw = remainder(yaw + preferences.turn * dt * k.yaw + k.drag.x, 2 * .pi)
        pitch = clamp(pitch + 0.75 * preferences.turn * dt * k.pitch + k.drag.y, -1.45, 1.45)

        switch mode {
        case .free where k.fall:
            // let go: free fall from here, starting with the velocity the camera had, still looking the same way
            let cm = camera(moved: 1), pl = Metric(at: cm.C).lower(cm.uo), rz = Flight.rotZ(cm.az)
            let n = cm.dir(cm.vF), nr = Flight.v4(n.x, rz * D3(n.y, n.z, n.w))

            beta = D3()
            ship = 0
            home = 0
            chart = 0
            sling = false
            P = rz * cm.C
            p = rz * D3(pl.y, pl.z, pl.w)
            pt = pl.x
            mode = .falling

            let c = camera(), g = Metric(at: c.C)
            let h = normalize(D3(g.dot(nr, c.eF), -g.dot(nr, c.eB), g.dot(nr, c.eU)))

            yaw = atan2(h.y, h.x)
            pitch = asin(clamp(h.z, -1, 1))
        case .free:
            // ease towards the speed asked for: slower near the hole, so it stays controllable there
            let D = Flight.look(yaw, pitch), R = normalize(cross(D, D3(0, 0, 1))), want = k.fwd * D + k.side * R

            let r = length(P), top = min(k.boost ? Tuning.sprintSpeed : Tuning.cruiseSpeed, 0.1 * boost * (r - disc.RH))
            let goal = length(want) > 0 ? top * normalize(want) : D3()

            beta += (goal - beta) * (1 - exp(-dt / Tuning.easeTime))

            if length(beta) < 0.002 {
                beta = D3()
                if length(want) == 0 { return }
            }

            // local speed to coordinate speed: light itself slows to a crawl near the horizon, seen from far away
            let n = P / r, lapse = sqrt(max(r * r - 2 * r + A2 + Q2, 0)) / r, vr = dot(beta, n)
            P += dt * preferences.fly * lapse * (beta - vr * n + lapse * vr * n)
            let r1 = length(P), lim = clamp(r1, disc.RH + 0.6, max(Tuning.farthest, 1.6 * settings.edge + 20, r))   // (a telescope's view starts far out: it can come in, not go further)

            if lim != r1 {   // up against the limit
                P *= lim / r1
                beta -= dot(beta, P / lim) * P / lim
            }
        case .falling:
            let r = rKS(P), s = clamp((r - disc.RH + 0.3) / 0.8, 0, 1)

            var rate = (sling ? 1.8 : 1) * Tuning.fallRate * clamp(pow(r / 6, 1.5), 0.02, 1.5) * mix(0.3, 1, s * s * (3 - 2 * s))   // proper time, M a second

            // far out (a slingshot round a big disc starts 1000s of M away), time runs faster: about 3 s for each halving of r, the
            // free fall's own time there being ∝ r^1.5. Inside 50 M, the pace is as it always was.
            if sling { rate = max(rate, pow(r, 1.5) / (3 * 2.0.squareRoot()) * Flight.ramp(r)) }

            // inside the gas (within 4 scale heights of the plane, the most it can be, out to the edge), all there is to see is its
            // glow: time runs 8× faster through it, so going through the disc takes about half a second, not 5
            if sling && r < settings.edge {
                let band = 4 * settings.height * r, x = clamp((abs(P.z) - 0.8 * band) / (0.5 * band), 0, 1)
                rate *= 1 + 7 * (1 - x * x * (3 - 2 * x))
            }

            let h = dt * boost * rate / 24

            for _ in 0..<24 {
                let a = geodesicRates(P, p, pt), b = geodesicRates(P + 0.5 * h * a.v, p + 0.5 * h * a.a, pt)
                let c = geodesicRates(P + 0.5 * h * b.v, p + 0.5 * h * b.a, pt), d = geodesicRates(P + h * c.v, p + h * c.a, pt)
                let dv: D3 = a.v + 2 * b.v + 2 * c.v + d.v, da: D3 = a.a + 2 * b.a + 2 * c.a + d.a

                chart += h * Apple.velocity(P, p, pt).x
                P += (h / 6) * dv
                p += (h / 6) * da
            }

            ship += 24 * h
            home += 24 * h * camera(moved: 1).slow

            if sling && length(P) > 50 && dot(P, geodesicRates(P, p, pt).v) > 0 {   // out again: hand over the controls
                let v = geodesicRates(P, p, pt).v, n = normalize(P)
                var f = Flight()

                f.P = P
                f.beta = v

                let look = -n

                f.yaw = atan2(look.y, look.x)
                f.pitch = asin(look.z)

                self = f
                return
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
