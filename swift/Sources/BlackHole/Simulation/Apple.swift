// An apple, let go from where the viewer is. It falls freely: a timelike geodesic of the same spacetime the light goes through, starting
// with the viewer's own velocity, worked out in double precision. Near a small hole tides tear it apart (AppleStrain.swift). Nothing heats
// or slows it (a bright disc would vaporise a real one, and a dense one stop it). Drawn far bigger than an apple is: a true one next to
// a hole of millions of Suns would be some 10⁻¹¹ of a pixel.
// How it is seen is worked out on the GPU (Shaders.metal, "the apple"): each ray meets it where it was when the light left it.
import Foundation
import Metal
import simd
import KerrPhysics

struct Apple {
    static let most = 4, entries = 1024, knots = 96      // at once; table entries over the time that can be seen; moments its light is worked out at
    private static let spin = 2 * Double.pi / 40         // it tumbles: a turn every 40 M of its own time

    /// A moment of the fall: place, time (Kerr–Schild, regular across the horizon), velocity, and three axes carried along without turning
    struct Moment { var t = 0.0, tau = 0.0, x = D3(), p = D3(), e = (D4(), D4(), D4()) }

    private(set) var path: [Moment] = []
    private(set) var pt = 0.0, size = 0.0, crossed: Double?, top = 0.0   // size: its radius, M; crossed: when it got to the horizon; top: the furthest out it gets
    private(set) var strain: AppleStrain?                // how it comes apart, if it does
    var born: Double { path[0].t }
    var ends: Double { path[path.count - 1].t }

    /// Let go just in front of the viewer, and a little below the middle of the view; at rest next to them
    init?(_ f: Flight, at now: Double) {
        let c = f.camera(moved: 1), RH = Kerr.horizon(a: settings.spin, q: settings.charge)
        size = min(max(0.08 * abs(c.dist - RH), 0.03), 0.4)

        let ahead = c.dir(c.vF), up = c.dir(c.vU), right = c.dir(c.vR), off = 5 * size * (ahead - 0.22 * up)
        let rz = double3x3(D3(cos(c.az), sin(c.az), 0), D3(-sin(c.az), cos(c.az), 0), D3(0, 0, 1))   // (by hand, the camera's frame is turned by az)

        func world(_ v: D4) -> D4 {
            let s = rz * D3(v.y, v.z, v.w)
            return D4(v.x, s.x, s.y, s.z)
        }

        let o = world(off), x = rz * c.C + D3(o.y, o.z, o.w), w = world(c.uo), g = Metric(at: x)

        // the same spatial velocity there, with the u^t that makes it a unit one (written so that it holds inside the ergosphere too)
        let v = D3(w.y, w.z, w.w), kv = dot(g.K, v), b = 1 + dot(v, v) + g.f * kv * kv, q = g.f * g.f * kv * kv + (1 - g.f) * b
        guard q >= 0, sqrt(q) - g.f * kv > 1e-9 else { return nil }

        let u = D4(b / (sqrt(q) - g.f * kv), v.x, v.y, v.z), low = g.lower(u)
        pt = low.x
        var m = Moment(t: now, tau: 0, x: x, p: D3(low.y, low.z, low.w), e: (world(right), world(up), world(ahead)))

        Apple.square(&m, pt)
        path = [m]
        fall(RH)
        guard path.count > 2, path.allSatisfy({ $0.t.isFinite && $0.x.x.isFinite && $0.e.0.x.isFinite }) else { return nil }

        strain = AppleStrain(path, pt: pt, size: size)
    }

    static func velocity(_ x: D3, _ p: D3, _ pt: Double) -> D4 {
        let g = Metric(at: x), fs = g.f * (dot(g.K, p) - pt)
        return D4(fs - pt, p.x - fs * g.K.x, p.y - fs * g.K.y, p.z - fs * g.K.z)
    }

    /// the axes made exactly square to the velocity and to each other (they stay so but for rounding)
    private static func square(_ m: inout Moment, _ pt: Double) {
        let g = Metric(at: m.x), u = velocity(m.x, m.p, pt)

        func unit(_ v: D4, _ on: [D4]) -> D4 {
            var a = v + g.dot(v, u) * u
            for b in on { a -= g.dot(a, b) * b }

            return a / sqrt(g.dot(a, a))
        }

        m.e.1 = unit(m.e.1, [])
        m.e.2 = unit(m.e.2, [m.e.1])
        m.e.0 = unit(m.e.0, [m.e.1, m.e.2])
    }

    /// Parallel transport: de^μ/dτ = −Γ^μ_αβ u^α e^β, the metric's slopes by central differences
    private static func carry(_ x: D3, _ u: D4, _ e: D4) -> D4 {
        let h = 1e-4 * max(length(x), 0.1), us = D3(u.y, u.z, u.w), es = D3(e.y, e.z, e.w)

        func slope(_ way: D3, _ v: D4) -> D4 {
            let l = length(way)
            guard l > 1e-12 else { return D4() }

            let s = h / l
            return (Metric(at: x + s * way).lower(v) - Metric(at: x - s * way).lower(v)) / (2 * s)
        }

        func along(_ i: Int) -> Double {
            var d = D3()

            d[i] = h
            return (Metric(at: x + d).dot(u, e) - Metric(at: x - d).dot(u, e)) / (2 * h)
        }

        let w = 0.5 * (slope(us, e) + slope(es, u) - D4(0, along(0), along(1), along(2)))
        let g = Metric(at: x), k = g.f * (g.K.x * w.y + g.K.y * w.z + g.K.z * w.w - w.x)

        return -D4(k - w.x, w.y - k * g.K.x, w.z - k * g.K.y, w.w - k * g.K.z)
    }

    private mutating func fall(_ RH: Double) {
        let r0 = rKS(path[0].x), stop = max(1 - sqrt(max(0, 1 - settings.spin * settings.spin - settings.charge * settings.charge)) + 0.1, 0.25)
        let last = path[0].t + max(2000, 8 * pow(r0, 1.5))   // (in case it goes into orbit, or away)
        var m = path[0]
        if r0 < RH { crossed = m.t }

        typealias D = (t: Double, x: D3, p: D3, e: (D4, D4, D4))

        func rate(_ m: Moment) -> D {
            let u = Apple.velocity(m.x, m.p, pt), g = geodesicRates(m.x, m.p, pt)
            return (u.x, g.v, g.a, (Apple.carry(m.x, u, m.e.0), Apple.carry(m.x, u, m.e.1), Apple.carry(m.x, u, m.e.2)))
        }

        func go(_ m: Moment, _ d: D, _ h: Double) -> Moment {
            Moment(t: m.t + h * d.t, tau: m.tau + h, x: m.x + h * d.x, p: m.p + h * d.p, e: (m.e.0 + h * d.e.0, m.e.1 + h * d.e.1, m.e.2 + h * d.e.2))
        }

        top = r0

        for _ in 0..<20000 {
            let r = rKS(m.x)
            if r < stop || m.t > last { break }

            let h = 0.015 * pow(r, 1.5), a = rate(m), b = rate(go(m, a, h / 2)), c = rate(go(m, b, h / 2)), d = rate(go(m, c, h))

            m = go(go(go(go(m, a, h / 6), b, h / 3), c, h / 3), d, h / 6)
            m.tau = path[path.count - 1].tau + h
            Apple.square(&m, pt)
            guard m.t.isFinite && m.x.x.isFinite && m.e.0.x.isFinite else { break }   // (deep inside, close to the inner horizon)

            path.append(m)
            top = max(top, rKS(m.x))
            if crossed == nil && rKS(m.x) < 1.02 * RH { crossed = m.t }
        }
    }

    /// how far out it is at a moment (nil once its path has ended)
    func radius(at t: Double) -> Double? { t > ends ? nil : rKS(path[find(t)].x) }

    private func find(_ t: Double) -> Int {   // the last moment at or before t
        var a = 0, b = path.count - 1

        while b - a > 1 {
            let m = (a + b) / 2
            if path[m].t <= t { a = m } else { b = m }
        }

        return a
    }

    /// No light from it can still arrive (from outside, its last light before the horizon has long faded: ×e^−1 every few M)
    func gone(at now: Double, from dist: Double) -> Bool { now > (crossed ?? ends) + 1.5 * dist + 120 || (crossed == nil && now > ends + 2.5 * (dist + top)) }

    // ── what the GPU is given (as AppleMoment, AppleInfo in Shaders.metal) ──
    struct Entry { var x = SIMD4<Float>(), v = SIMD4<Float>(), u = SIMD4<Float>(), e1 = SIMD4<Float>(), e2 = SIMD4<Float>(), e3 = SIMD4<Float>() }
    struct Info { var when = SIMD4<Float>(), what = SIMD4<Float>(), axis = SIMD4<Float>() }

    private func entry(_ m: Moment, knot: Double, turn az: Double) -> Entry {
        let u = Apple.velocity(m.x, m.p, pt), g = Metric(at: m.x), c = cos(az), s = sin(az)
        func r(_ v: D4) -> SIMD4<Float> { SIMD4<Float>(D4(v.x, c * v.y + s * v.z, c * v.z - s * v.y, v.w)) }   // (into the camera's frame)
        let x = r(D4(0, m.x.x, m.x.y, m.x.z)), v = r(u / u.x)
        return Entry(x: SIMD4(x.y, x.z, x.w, Float(knot)), v: SIMD4(v.y, v.z, v.w, Float(m.tau)), u: r(u), e1: r(g.lower(m.e.0)), e2: r(g.lower(m.e.1)), e3: r(g.lower(m.e.2)))
    }

    /// The fall from `back` before now till now, evenly in time, seen from a camera turned by az
    func table(now: Double, back: Double, az: Double) -> [Entry] {
        let h = back / Double(Apple.entries - 1)
        var i = find(now - back)

        return (0..<Apple.entries).map { n in
            let t = min(max(now - back + Double(n) * h, born), ends)
            while i < path.count - 2 && path[i + 1].t <= t { i += 1 }

            let a = path[i], b = path[i + 1], d = b.t - a.t, f = (t - a.t) / d
            let ua = Apple.velocity(a.x, a.p, pt), ub = Apple.velocity(b.x, b.p, pt)

            func cubic(_ x: D3, _ y: D3, _ vx: D3, _ vy: D3) -> D3 {
                let f2 = f * f, f3 = f2 * f
                return (2 * f3 - 3 * f2 + 1) * x + (f3 - 2 * f2 + f) * d * vx + (3 * f2 - 2 * f3) * y + (f3 - f2) * d * vy
            }

            var m = Moment(t: t, tau: a.tau + f * (b.tau - a.tau), x: D3(), p: a.p + f * (b.p - a.p), e: (a.e.0 + f * (b.e.0 - a.e.0), a.e.1 + f * (b.e.1 - a.e.1), a.e.2 + f * (b.e.2 - a.e.2)))

            m.x = cubic(a.x, b.x, D3(ua.y, ua.z, ua.w) / ua.x, D3(ub.y, ub.z, ub.w) / ub.x)
            return entry(m, knot: (Double(i) + f) / Double(path.count - 1) * Double(Apple.knots - 1), turn: az)
        }
    }

    /// The moments the disc's light on it is worked out at: evenly along its path's steps, so closer together where it falls faster
    func moments() -> [Entry] {
        (0..<Apple.knots).map { k in
            let i = Double(k) / Double(Apple.knots - 1) * Double(path.count - 1)
            return entry(path[min(Int(i.rounded()), path.count - 1)], knot: Double(k), turn: 0)
        }
    }

    func info(now: Double, back: Double) -> Info {
        // (near the small holes that break it, all this lasts under a second, and an apple just let go hardly turns in it)
        let turning = strain == nil ? Apple.spin : 0

        return Info(when: SIMD4(Float(-back), Float(back / Double(Apple.entries - 1)), Float(max(born - now, -back)), Float(ends - now)),
             what: SIMD4(Float(size), Float(turning), Float(5500 * settings.band), Float(top)), axis: SIMD4(simd_normalize(SIMD3<Float>(0.30, 0.90, 0.25)), strain == nil ? 0 : 1))
    }

    /// How far the path strays from what it should be: |u·u + 1| and the axes' worst mismatch, over the whole of it (--applecheck)
    func errors() -> (unit: Double, axes: Double) {
        var a = 0.0, b = 0.0

        for m in path {
            let g = Metric(at: m.x), u = Apple.velocity(m.x, m.p, pt)

            a = max(a, abs(g.dot(u, u) + 1))
            b = max(b, abs(g.dot(m.e.0, u)), abs(g.dot(m.e.1, u)), abs(g.dot(m.e.2, u)), abs(g.dot(m.e.0, m.e.1)), abs(g.dot(m.e.0, m.e.0) - 1))
        }

        return (a, b)
    }
}
