// `--grtest`: the relativistic gas solver (Simulation/GRMHD.swift) against answers known exactly or published.
import Foundation
import KerrPhysics
import Metal

enum GRMHDTests {
    static func run() {
        let dev = MTLCreateSystemDefaultDevice()!

        shocks(dev)
        wave(dev)
        chessboard(dev)
        bondi(dev)
        torus(dev)
    }

    /// Two shocks of Komissarov 1999 (MNRAS 303, 343; Table 1 as corrected in his 2002 erratum), which move unchanged at a known speed: how far
    /// the gas is from the shifted start, and how far the shock has really gone
    private static func shocks(_ dev: MTLDevice) {
        struct Side { var rho, p, ux, uy, by: Double }
        let cases: [(String, Side, Side, Double, Double, Double, Double)] = [
            ("fast", Side(rho: 1, p: 1, ux: 25, uy: 0, by: 25.02), Side(rho: 25.48, p: 367.5, ux: 1.091, uy: 0.3923, by: 49), 20, 0.2, 2.5, 0.12),
            ("slow", Side(rho: 1, p: 10, ux: 1.53, uy: 0, by: 18.28), Side(rho: 3.323, p: 55.36, ux: 0.9571, uy: -0.6822, by: 14.49), 10, 0.5, 2, 0.8),
        ]

        for (name, l, r, bx, speed, time, cfl) in cases {
            let n = 400
            guard let s = try? GRMHD(dev: dev, n: (n, 1, 1), gamma: 4.0 / 3, r: (1, 2), flat: (4, 1, 1)) else { return print("grtest: no solver") }

            s.cfl = cfl
            s.grid.sigmaMax = 1e9
            s.grid.gammaMax = 1e3
            s.grid.wrap2 = 1

            for i in 0...n {
                // (their By is measured at rest, and so is *F^{yt})
                let x = (Double(i) + 0.5) * 0.01 - 2, c = x < -0.5 ? l : r, at = s.index(i, 0, 0)

                s.prims[at] = GRMHD.Prim(rho: Float(c.rho), u: Float(c.p * 3), v1: Float(c.ux), v2: Float(c.uy), b1: Float(bx), b2: Float(c.by))
                for j in 0...1 {
                    s.faces[8 * s.index(i, j, 0) + 5] = Float(bx)
                    s.faces[8 * s.index(i, j, 0) + 6] = Float(c.by)
                }
            }

            s.begin()
            let ok = s.advance(by: time)

            // the place where the density is halfway, against where it should be
            let mid = Float(0.5 * (l.rho + r.rho)), at = (0..<n).first { s.prims[s.index($0, 0, 0)].rho > mid } ?? 0
            let went = (Double(at) + 0.5) * 0.01 - 2 + 0.5
            var off = 0.0

            for i in 0..<n {
                let x = (Double(i) + 0.5) * 0.01 - 2, c = x < -0.5 + speed * time ? l : r
                off += abs(Double(s.prims[s.index(i, 0, 0)].rho) - c.rho) / Double(n) / r.rho
            }

            print(String(format: "grtest: %@ shock: went %.3f (should be %.3f, cells of 0.01), density off by %.2f%% on average%@", name, went, speed * time, 100 * off, ok ? "" : " — WENT BAD"))
        }
    }

    /// An Alfvén wave of any height, turning as it goes (Del Zanna et al. 2007, A&A 473, 11, § 4.1: exact), once round a periodic box along x: how the
    /// error falls as the cells do
    private static func wave(_ dev: MTLDevice) {
        var last = 0.0

        for n in [16, 32, 64, 128] {
            let rho = 1.0, p = 1.0, b0 = 1.0, eta = 1.0, gam = 5.0 / 3, w = rho + gam / (gam - 1) * p
            let x = 2 * eta * b0 * b0 / (w + b0 * b0 * (1 + eta * eta)), va = (b0 * b0 / (w + b0 * b0 * (1 + eta * eta)) * 2 / (1 + (1 - x * x).squareRoot())).squareRoot()
            guard let s = try? GRMHD(dev: dev, n: (n, 1, 1), gamma: gam, r: (1, 2), flat: (1, 1, 1)) else { return }

            s.cfl = 0.4
            s.grid.sigmaMax = 1e9
            s.grid.wrap1 = 1
            s.grid.wrap2 = 1

            func exact(_ x: Double) -> (Double, Double, Double, Double) {
                let (c, d) = (cos(2 * .pi * x), sin(2 * .pi * x))
                return (eta * b0 * c, eta * b0 * d, -va * eta * c, -va * eta * d)
            }

            for i in 0...n { for j in 0...1 {
                let e = exact((Double(i) + 0.5) / Double(n)), g = 1 / (1 - va * va * eta * eta).squareRoot(), at = s.index(i, j, 0)

                s.prims[at] = GRMHD.Prim(rho: Float(rho), u: Float(p / (gam - 1)), v1: 0, v2: Float(g * e.2), v3: Float(g * e.3), b1: Float(b0), b2: Float(e.0), b3: Float(e.1))
                s.faces[8 * at + 5] = Float(b0)
                s.faces[8 * at + 6] = Float(e.0)
                s.faces[8 * at + 7] = Float(e.1)
            } }

            s.begin()
            let ok = s.advance(by: 1 / va)
            let off = (0..<n).map { abs(Double(s.prims[s.index($0, 0, 0)].b2) - exact((Double($0) + 0.5) / Double(n)).0) }.reduce(0, +) / Double(n)

            print(String(format: "grtest: Alfvén wave, %d cells: off by %.2e%@%@", n, off, last > 0 ? String(format: " (order %.2f)", log2(last / off)) : "", ok ? "" : " — WENT BAD"))
            last = off
        }
    }

    /// A weak field that alternates from cell to cell, on gas moving steadily across the grid: no gas could carry it, so it should fade. (The plain
    /// average of Gardiner & Stone 2005, E° (eq. 41), leaves it: see corner in grmhd.metal.)
    private static func chessboard(_ dev: MTLDevice) {
        let n = 32
        guard let s = try? GRMHD(dev: dev, n: (n, n, 1), gamma: 5.0 / 3, r: (1, 2), flat: (1, 1, 1)) else { return }

        s.cfl = 0.4
        s.grid.wrap1 = 1
        s.grid.wrap2 = 1

        // (from a potential on the cells' corners, so that no field line ends; smooth along neither)
        func b(_ i: Int, _ j: Int) -> (Float, Float) {
            let odd: Float = (i + j) % 2 == 0 ? 1e-3 : -1e-3
            return (odd, -odd)
        }

        for j in 0...n { for i in 0...n {
            let at = s.index(i, j, 0), f = b(i % n, j % n)
            s.prims[at] = GRMHD.Prim(rho: 1, u: 1, v1: 0.3, v2: 0.2)   // (a cell's own field: the mean of its faces', which is nothing)
            s.faces[8 * at + 5] = f.0
            s.faces[8 * at + 6] = f.1
        } }

        func left() -> Double {
            var sum = 0.0
            for j in 0..<n { for i in 0..<n { sum += pow(Double(s.faces[8 * s.index(i, j, 0) + 5]), 2) } }
            return (sum / Double(n * n)).squareRoot()
        }

        s.begin()

        let start = left(), ok = s.advance(by: 1)

        print(String(format: "grtest: a chessboard in the field: %.1e of it left after %d cells' light-crossing%@", left() / start, n, ok ? "" : " — WENT BAD"))
    }

    /// Gas falling straight in (Michel 1972; the test of Gammie et al. 2003 § 4.5: sonic point 8 M, γ = 4/3), which should stay as it is, and the
    /// same with a field along it, which changes nothing
    private static func bondi(_ dev: MTLDevice) {
        for (name, b) in [("", 0.0), (", with a radial field", 1.0)] {
            var last = 0.0

            for n in [32, 64, 128] {
                let gam = 4.0 / 3, rc = 8.0
                guard let s = try? GRMHD(dev: dev, n: (n, n, 4), gamma: gam, r: (1.5, 20)) else { return }

                s.grid.hold = 1

                // Michel's constants from the sonic point: u_c² = 1/2r_c, its sound speed, then T(r) by halving
                let nn = 1 / (gam - 1), uc = (1 / (2 * rc)).squareRoot(), vc2 = uc * uc / (1 - 3 * uc * uc), Tc = nn * vc2 / ((nn + 1) * (1 - nn * vc2))
                let c1 = pow(Tc, nn) * uc * rc * rc, c2 = pow(1 + (1 + nn) * Tc, 2) * (1 - 2 / rc + uc * uc)

                func state(_ r: Double) -> (rho: Double, u: Double, ur: Double) {
                    func f(_ T: Double) -> Double { pow(1 + (1 + nn) * T, 2) * (1 - 2 / r + pow(c1 / (r * r * pow(T, nn)), 2)) - c2 }
                    // (two roots, either side of the least: the slow, hot one outside the sonic point, the fast one inside)
                    var lo = 1e-4, hi = 10.0, best = 1e-4, least = Double.infinity

                    for k in 0..<4000 {
                        let T = 1e-4 * pow(1e5, Double(k) / 4000)
                        if f(T) < least { (least, best) = (f(T), T) }
                    }

                    if r > rc { lo = best } else { hi = best }
                    let up = f(hi) > f(lo)

                    for _ in 0..<80 {
                        let m = 0.5 * (lo + hi)
                        if (f(m) > 0) == up { hi = m } else { lo = m }
                    }

                    let T = 0.5 * (lo + hi), rho = pow(T, nn)
                    return (rho, nn * rho * T, -c1 / (r * r * rho))
                }

                let scale = 1 / state(2).rho

                for k in 0..<4 { for j in 0...n { for i in 0...n {
                    let r = s.r(Double(i) + 0.5), st = state(r), at = s.index(i, j, k), z = 2 / r
                    // u^t in Kerr–Schild from u·u = −1, then past the resting observers
                    let ut = (z * st.ur + (st.ur * st.ur + 1 - z).squareRoot()) / (1 - z), utKS = abs(1 - z) < 1e-9 ? (1 + st.ur * st.ur * 2) / (-2 * st.ur) : ut
                    let v = st.ur + utKS * z / (1 + z)

                    s.prims[at] = GRMHD.Prim(rho: Float(st.rho * scale), u: Float(st.u * scale), v1: Float(v / r), b1: Float(b / (r * r * r)))

                    let (th, d1, _) = s.theta((Double(j) + 0.5) / Double(n))
                    s.faces[8 * at + 5] = j < n ? Float(b * sin(th) * d1) : 0
                } } }

                if n == 128 { s.pace(most: 4) }

                let start = (0..<n).map { s.prims[s.index($0, n / 2, 0)].rho }

                s.begin()
                let ok = s.advance(by: 50)
                // (the ends left out: what comes in past the outer one is only a copy)
                let off = (n / 16..<(n * 3 / 4)).map { abs(Double(s.prims[s.index($0, n / 2, 0)].rho / start[$0]) - 1) }.reduce(0, +) / Double(n * 3 / 4 - n / 16)

                print(String(format: "grtest: infall%@, %d radii: density off by %.2e after 50 M%@%@", name, n, off, last > 0 ? String(format: " (order %.2f)", log2(last / off)) : "", ok ? "" : " — WENT BAD"))
                last = off
            }
        }
    }

    /// The resting torus without a field: should stay
    private static func torus(_ dev: MTLDevice) {
        guard let s = GRMHD.torus(dev: dev, n: (128, 64, 4), a: 0.9375, inner: 6, peak: 12, gamma: 4.0 / 3, outer: 50, beta: nil) else { return }

        func total() -> (Double, Float) {
            var m = 0.0, top: Float = 0

            for k in 0..<s.n.2 { for j in 0..<s.n.1 { for i in 0..<s.n.0 where s.r(Double(i) + 0.5) > 6 {
                m += Double(s.faces[8 * s.index(i, j, k)])
                top = max(top, s.prims[s.index(i, j, k)].rho)
            } } }
            return (m, top)
        }

        let a = total(), ok = s.advance(by: 200), b = total()
        print(String(format: "grtest: torus at rest, 200 M: mass ×%.4f, peak density ×%.4f, %d steps, %d cells mended a step%@", b.0 / a.0, b.1 / a.1, s.steps, s.mended / max(s.steps, 1) / 2, ok ? "" : " — WENT BAD"))
    }
}

extension GRMHDTests {
    /// `--grrun FILE`: an arrested disc (Narayan et al. 2022 § 2's torus and field) run on from FILE, or from the start, and saved there. BH_GR: its spin, cells
    /// in r, θ, φ, the outer radius, the squeeze, and the time to run to; a line every 100 M, averages of 10 looks
    static func long(_ path: String) {
        let o = (ProcessInfo.processInfo.environment["BH_GR"] ?? "0.9375,128,64,64,1000,0.4,10000").split(separator: ",").compactMap { Double($0) }
        let url = URL(fileURLWithPath: path)
        let dev = MTLCreateSystemDefaultDevice()!
        guard o.count == 7 || o.count == 8 else { return print("grrun: can't start") }   // (the eighth: the hole's charge)

        let q = o.count == 8 ? o[7] : 0

        // (gas saved round a hole of another spin is moved to this one, as the app does: to see whether it settles to what this spin's own run gives)
        var old = GRMHD.load(url, dev: dev)
        if let g = old, abs(g.a - o[0]) > 1e-3 || abs(g.q - q) > 1e-3 { old = GRMHD.adapt(g, a: o[0], q: q) }

        guard let s = old ?? GRMHD.torus(dev: dev, n: (Int(o[1]), Int(o[2]), Int(o[3])), a: o[0], q: q, inner: 20, peak: 42, gamma: 13.0 / 9, outer: o[4], squeeze: o[5], beta: 100, arrested: true)
        else { return print("grrun: can't start") }

        if old == nil {
            s.grid.rhoMin = 1e-6
            s.grid.uMin = 1e-8
            s.grid.sigmaMax = 100
        } else { print("grrun: on from \(s.t)") }

        print("grrun: blocks \(s.blocks)")

        if let m = ProcessInfo.processInfo.environment["BH_GRSIGMA"].flatMap(Float.init) { s.grid.sigmaMax = m }

        s.pace(most: Int(ProcessInfo.processInfo.environment["BH_GRSHELLS"] ?? "6")!)
        print("grrun: shells from \(s.joins.map { String(format: "%.1f", s.r(Double($0.i))) })")

        let hole = Kerr.horizon(a: s.a)
        var saved = s.t

        while s.t < o[6] {
            var sum = GRMHD.Fall(), inner = 0.0
            let g = s.gpu, n = s.steps, m = s.mended

            for _ in 0..<10 {
                guard s.advance(by: 10) else { return print("grrun: went bad at \(s.t)") }
                let f = s.fall(at: 5), h = s.fall(at: hole)

                sum.mdot += f.mdot / 10
                sum.energy += f.energy / 10
                sum.phi += h.phi / 10
                inner += h.mdot / 10
            }

            let cells = Double(s.n.0 * s.n.1 * s.n.2), k = Double(s.steps - n)
            print(String(format: "%6.0f  mdot %.4f (%.2f at the horizon)  phi %.1f  efficiency %.2f  | %.1f steps an M, %.2f ms a step, %.0f M cell-steps/s, %.1f M/s, mended %.2f%%", s.t, sum.mdot, inner, sum.arrest, sum.efficiency,
                         k / 100, (s.gpu - g) / k * 1e3, cells * k / (s.gpu - g) / 1e6, 100 / (s.gpu - g), 50 * Double(s.mended - m) / k / cells))
            fflush(stdout)

            if let from = ProcessInfo.processInfo.environment["BH_GRKEEP"].flatMap(Double.init), s.t > from - 1 {   // (a packed one of each 100 M from then on)
                try? s.packed().write(to: url.deletingPathExtension().appendingPathExtension(String(format: "%05.0f.bhgas", s.t)))
            }

            if s.t - saved >= 500 || s.t >= o[6] {
                try? s.save(url)
                saved = s.t
            }
        }
    }

    /// How much of a saved gas alternates from cell to cell like a chessboard, in each plane of the grid: what is left of it by the filter
    /// (1, −2, 1)/4 both ways, which passes that pattern whole and nothing that is even along either; next to how much the gas varies at all.
    /// "keeps": how far that keeps its sign four cells on: 1 for a chessboard, 0 for turbulence's finest eddies
    static func grain(_ path: String) {
        guard let g = GRMHD.load(URL(fileURLWithPath: path), dev: MTLCreateSystemDefaultDevice()!) else { return }

        let p = g.prim.contents().bindMemory(to: GRMHD.Prim.self, capacity: g.prim.length / MemoryLayout<GRMHD.Prim>.stride), n = g.n
        let names = ["ln rho", "ln heat", "v r", "v th", "v ph", "b r", "b th", "b ph", "ln b2"]

        print(String(format: "t %.0f, spin %.2f", g.t, g.a))

        for (from, to) in [(1.5, 3.0), (3.0, 6.0), (6.0, 12.0), (12.0, 25.0)] {
            let i0 = (0..<n.0).first { g.r(Double($0)) > from } ?? 0, i1 = (0..<n.0).last { g.r(Double($0)) < to } ?? 0, j0 = n.1 / 5, j1 = n.1 - n.1 / 5

            func value(_ q: Int, _ i: Int, _ j: Int, _ k: Int) -> Double {
                let c = p[g.index(i, j, (k + n.2) % n.2)], r = g.r(Double(i) + 0.5), th = g.theta((Double(j) + 0.5) / Double(n.1))
                let s = [r, r * th.2, r * sin(th.0)], f = pow(r, 1.25)

                switch q {
                case 0: return log(Double(c.rho))
                case 1: return log(Double(c.u / c.rho))
                case 2: return Double(c.v1) * s[0]
                case 3: return Double(c.v2) * s[1]
                case 4: return Double(c.v3) * s[2]
                case 5: return Double(c.b1) * s[0] * f
                case 6: return Double(c.b2) * s[1] * f
                case 7: return Double(c.b3) * s[2] * f
                default: return log(pow(Double(c.b1) * s[0], 2) + pow(Double(c.b2) * s[1], 2) + pow(Double(c.b3) * s[2], 2))
                }
            }

            print(String(format: "r %.1f to %.1f M: chessboard rms over the gas's own, %%, (keeps its sign), in planes r-th, r-ph, th-ph", from, to))

            for q in 0..<9 {
                var line = names[q].padding(toLength: 9, withPad: " ", startingAt: 0), sum = 0.0, square = 0.0, count = 0.0

                for k in 0..<n.2 { for j in j0..<j1 { for i in i0..<i1 {
                    let v = value(q, i, j, k)
                    sum += v
                    square += v * v
                    count += 1
                } } }

                let own = (square / count - pow(sum / count, 2)).squareRoot()

                for (u, v) in [((1, 0, 0), (0, 1, 0)), ((1, 0, 0), (0, 0, 1)), ((0, 1, 0), (0, 0, 1))] {
                    func odd(_ i: Int, _ j: Int, _ k: Int) -> Double {
                        var s = 0.0

                        for a in -1...1 { for b in -1...1 {
                            s += (a == 0 ? 2 : -1) * (b == 0 ? 2 : -1) * value(q, i + a * u.0 + b * v.0, j + a * u.1 + b * v.1, k + a * u.2 + b * v.2) / 16
                        } }

                        return s
                    }

                    var same = 0.0, all = 0.0, m = 0.0

                    for k in stride(from: 0, to: n.2, by: 2) { for j in j0..<j1 { for i in i0..<i1 {
                        let h = odd(i, j, k)
                        all += h * h
                        same += h * odd(i + 4 * v.0, j + 4 * v.1, k + 4 * v.2)
                        m += 1
                    } } }

                    line += String(format: "  %5.2f (%+.2f)", 100 * (all / m).squareRoot() / own, same / all)
                }

                print(line)
            }
        }
    }

    /// `--grpackcheck FILE`: how far packing a saved gas moves each quantity, and the field and accretion at the hole
    static func packing(_ path: String) {
        let dev = MTLCreateSystemDefaultDevice()!
        guard let s = GRMHD.load(URL(fileURLWithPath: path), dev: dev), let o = GRMHD.unpack(s.packed(), dev: dev) else { return print("grpackcheck: can't read it") }

        for (name, f) in [("ρ", { $0.rho }), ("u", { $0.u }), ("v1", { $0.v1 }), ("v2", { $0.v2 }), ("v3", { $0.v3 }), ("B1", { $0.b1 }), ("B2", { $0.b2 }), ("B3", { $0.b3 })] as [(String, (GRMHD.Prim) -> Float)] {
            var off = 0.0, all = 0.0, most = 0.0, at = (0, 0, 0), bad = 0

            for k in 0..<s.n.2 { for j in 0..<s.n.1 { for i in 0..<s.n.0 {
                let x = Double(f(s.prims[s.index(i, j, k)])), y = Double(f(o.prims[o.index(i, j, k)]))
                if !y.isFinite { bad += 1 }

                off += (x - y) * (x - y)
                all += x * x

                if abs(x - y) / (abs(x) + 1e-30) > most {
                    most = abs(x - y) / (abs(x) + 1e-30)
                    at = (i, j, k)
                }
            } } }

            print("grpackcheck: \(name) off by \(String(format: "%.2e", (off / all).squareRoot())) (rms), most \(String(format: "%.1e", most)) of itself at \(at), \(bad) not numbers")
        }

        for (name, g) in [("before", s), ("after", o)] {
            let h = g.fall(at: Kerr.horizon(a: g.a, q: g.q))
            print("grpackcheck: \(name): mdot \(h.mdot), phi \(h.arrest), efficiency \(h.efficiency)")
        }
    }
}

extension GRMHD {
    /// The formulas' hot flow (04-hot-flow.metal) laid on this grid: for checking that both ways of drawing the radio view agree. Outside the
    /// innermost stable orbit only; the field's direction as there
    static func formulas(_ dev: MTLDevice, _ l: Settings) -> GRMHD? {
        let a = l.spin, rh = Kerr.horizon(a: a), isco = Kerr.isco(a: a), n = (160, 96, 8), x = log(rh), outer = 60.0, span = (log(outer) - x) / (Double(n.0) - 5.5)
        guard let s = try? GRMHD(dev: dev, n: n, a: a, gamma: 13.0 / 9, r: (exp(x - 5.5 * span), outer), squeeze: 1) else { return nil }

        let pitch = l.pitch * .pi / 180

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = s.r(Double(i) + 0.5), (th, d1, _) = s.theta((Double(j) + 0.5) / Double(n.1)), s2 = sin(th) * sin(th), S = r * r + a * a * cos(th) * cos(th), z = 2 * r / S, D = r * r - 2 * r + a * a
            let tt = -(1 - z), tp = -a * z * s2, pp = s2 * (r * r + a * a + a * a * z * s2), om = 1 / (pow(r, 1.5) + a), nn = -(tt + 2 * tp * om + pp * om * om), h = cos(th) / l.hotH
            var p = Prim(rho: 1e-8, u: 1e-10)

            if r > isco, nn > 1e-3 {
                let ut = 1 / nn.squareRoot(), beta = max(l.beta0 * exp(-h * h), min(0.3, l.beta0)), R = (l.rHigh * beta * beta + 1) / (1 + beta * beta)
                let rho = pow(r, -1.1) * exp(-0.5 * h * h), heat = l.hotH * l.hotH / r * 1.5 * (2 + R) / R
                // b in Boyer–Lindquist, then Kerr–Schild; B^i = b^i u^t − b^t u^i
                let br = -sin(pitch), bt = 2 * r / D * br, bth = -l.vert / r, bph = cos(pitch) / (r * max(sin(th), 0.05)) + a / D * br
                let B = (br * ut, bth * ut, bph * ut - bt * ut * om), ks = ((1 + z), -a * s2 * (1 + z), s2 * (S + a * a * s2 * (1 + z)))
                let lr = ut * (z + ks.1 * om - 0 * z), lp = ut * (tp + pp * om), bu = B.0 * lr + B.2 * lp
                let b2 = (ks.0 * B.0 * B.0 + 2 * ks.1 * B.0 * B.2 + ks.2 * B.2 * B.2 + S * B.1 * B.1 + bu * bu) / (ut * ut), f = (2 * 4 / 9 * rho * heat / beta / b2).squareRoot()

                p = Prim(rho: Float(rho), u: Float(rho * heat), v1: Float(ut * z / (1 + z) / r), v3: Float(ut * om), b1: Float(f * B.0 / r), b2: Float(f * B.1 / d1), b3: Float(f * B.2))
            }

            s.prims[s.index(i, j, k)] = p
        } } }

        return s
    }
}
