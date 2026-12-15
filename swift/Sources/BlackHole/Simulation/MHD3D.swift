// A 3-D magnetised gas, step one: the local patch of a disc that turbulence grows in, by itself (the shearing box). Opt-in, and for now
// only a test (--mritest): it must reproduce the published growth of the magnetorotational instability before it goes near the app.
//
// Isothermal ideal MHD in a frame turning with the orbit at Ω (Hawley, Gammie & Balbus 1995): the gas's own velocity v, with the
// Coriolis force −2Ω×v and the tide 2qΩ²x x̂, so the orbit's shear v = −qΩx ŷ is an exact steady state (q = 3/2: Keplerian).
// Units: Ω = 1, ρ₀ = 1, c_s = 1 (so H = 1), B in units where its pressure is B²/2.
// Scheme: finite volumes, MC-limited linear reconstruction, Rusanov (local Lax–Friedrichs) fluxes, Heun's second-order steps; ∇·B kept
// down by mixed GLM cleaning (Dedner et al. 2002; Mignone & Tzeferacos 2010). Boundaries: shearing-periodic in x (a copy of the box,
// slid along the orbit by qΩL_x t, its v_y offset by qΩL_x), periodic in y and z.
import Foundation
import Metal

final class MHDBox {
    struct P {
        var n: SIMD4<Int32>
        var L: SIMD4<Float>
        var dt: Float, t: Float, q: Float, cs: Float, ch: Float, alpha: Float
        var stage: Int32, va2: Float
    }

    let dev: MTLDevice, queue: MTLCommandQueue, step: MTLComputePipelineState
    let n: (Int, Int, Int), L: (Double, Double, Double)
    var buf: [MTLBuffer], cur = 0, t = 0.0, stepsTaken = 0, gpuTime = 0.0
    let q = 1.5, cs = 1.0
    var vAmax = 10.0   // (in c_s: the floor's cap on the Alfvén speed)

    /// Its Metal code (Resources/Gas3D/box.metal), compiled on its own: it shares nothing with the renderer's shaders
    static var source: String { get throws { try String(contentsOf: resource("Gas3D").appendingPathComponent("box.metal"), encoding: .utf8) } }

    init(dev: MTLDevice, n: (Int, Int, Int), L: (Double, Double, Double)) throws {
        self.dev = dev
        queue = dev.makeCommandQueue()!
        self.n = n
        self.L = L

        let lib = try dev.makeLibrary(source: MHDBox.source, options: nil)
        step = try dev.makeComputePipelineState(function: lib.makeFunction(name: "mhdStep")!)
        let bytes = n.0 * n.1 * n.2 * 32
        buf = (0..<3).map { _ in dev.makeBuffer(length: bytes, options: .storageModeShared)! }
    }

    var cells: UnsafeMutablePointer<SIMD8<Float>> { buf[cur].contents().bindMemory(to: SIMD8<Float>.self, capacity: n.0 * n.1 * n.2) }
    func x(_ i: Int) -> Double { -0.5 * L.0 + (Double(i) + 0.5) * L.0 / Double(n.0) }
    func z(_ k: Int) -> Double { -0.5 * L.2 + (Double(k) + 0.5) * L.2 / Double(n.2) }

    /// fastest signal, for the time step: the shear at the box's edge plus the fast magnetosonic speed
    func maxSpeed() -> Double {
        var m = 0.0
        let c = cells

        for i in 0..<(n.0 * n.1 * n.2) {
            let u = c[i], d = Double(max(u[0], 1e-6)), v = (Double(u[1]) * Double(u[1]) + Double(u[2]) * Double(u[2]) + Double(u[3]) * Double(u[3])).squareRoot() / d
            let b2 = Double(u[4] * u[4] + u[5] * u[5] + u[6] * u[6]) / d

            m = max(m, v + (cs * cs + b2).squareRoot())
        }

        return m
    }

    /// (the time step is set again every 50 steps: while the instability grows, the speeds can double within an orbit)
    func advance(by span: Double, cfl: Double = 0.3) {
        let end = t + span

        while t < end - 1e-12 {
            let dmin = min(L.0 / Double(n.0), L.1 / Double(n.1), L.2 / Double(n.2)), left = end - t
            let dt0 = cfl * dmin / maxSpeed(), steps = min(max(Int((left / dt0).rounded(.up)), 1), 50)

            chunk(dt: min(dt0, left / Double(max(Int((left / dt0).rounded(.up)), 1))), steps: steps, cfl: cfl, dmin: dmin)
        }
    }

    @discardableResult private func chunk(dt: Double, steps: Int, cfl: Double, dmin: Double) -> Double {
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(step)

        var p = P(n: SIMD4(Int32(n.0), Int32(n.1), Int32(n.2), 0), L: SIMD4(Float(L.0), Float(L.1), Float(L.2), 0), dt: Float(dt), t: 0, q: Float(q), cs: Float(cs),
                  ch: Float(cfl * dmin / dt), alpha: 0.4, stage: 0, va2: Float(vAmax * vAmax))
        let g = MTLSize(width: n.0, height: n.1, depth: n.2), tg = MTLSize(width: min(n.0, 8), height: min(n.1, 8), depth: 4)

        for _ in 0..<steps {
            let (a, b, c) = (cur, (cur + 1) % 3, (cur + 2) % 3)

            p.t = Float(t)
            p.stage = 0
            e.setBytes(&p, length: MemoryLayout<P>.stride, index: 0)
            e.setBuffer(buf[a], offset: 0, index: 1)
            e.setBuffer(buf[a], offset: 0, index: 2)
            e.setBuffer(buf[b], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            p.t = Float(t + dt)
            p.stage = 1
            e.setBytes(&p, length: MemoryLayout<P>.stride, index: 0)
            e.setBuffer(buf[b], offset: 0, index: 1)
            e.setBuffer(buf[a], offset: 0, index: 2)
            e.setBuffer(buf[c], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            cur = c
            t += dt
        }

        e.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        stepsTaken += steps
        gpuTime += cb.gpuEndTime - cb.gpuStartTime
        return cb.gpuEndTime - cb.gpuStartTime
    }

    func rms(_ c: Int) -> Double {
        var s = 0.0
        let u = cells, N = n.0 * n.1 * n.2
        for i in 0..<N { s += Double(u[i][c]) * Double(u[i][c]) }

        return (s / Double(N)).squareRoot()
    }

    /// max |∇·B| dx / |B|, central differences
    func divB() -> Double {
        let u = cells
        var m = 0.0, b = 1e-30
        func at(_ i: Int, _ j: Int, _ k: Int) -> SIMD8<Float> { u[(((k + n.2) % n.2) * n.1 + (j + n.1) % n.1) * n.0 + min(max(i, 0), n.0 - 1)] }

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 1..<(n.0 - 1) {
            let ry: Double = (L.0 / Double(n.0)) / (L.1 / Double(n.1)), rz: Double = (L.0 / Double(n.0)) / (L.2 / Double(n.2))
            let gx: Double = Double(at(i + 1, j, k)[4] - at(i - 1, j, k)[4]) / 2
            let gy: Double = Double(at(i, j + 1, k)[5] - at(i, j - 1, k)[5]) / 2 * ry
            let gz: Double = Double(at(i, j, k + 1)[6] - at(i, j, k - 1)[6]) / 2 * rz
            let dv = gx + gy + gz

            m = max(m, abs(dv))
            let c = at(i, j, k)
            b = max(b, Double((c[4] * c[4] + c[5] * c[5] + c[6] * c[6]).squareRoot()))
        } } }

        return m / b
    }

    /// The linear MRI with a vertical field (Balbus & Hawley 1991): a mode e^{ikz} grows at s, s⁴ + s²(κ² + 2ω_A²) + ω_A²(ω_A² − 2qΩ²) = 0,
    /// ω_A = k v_A, κ² = 2(2 − q)Ω²: fastest, (q/2)Ω = 0.75 Ω, at ω_A² = 15/16 Ω²
    static func growth(kvA w: Double, q: Double = 1.5) -> Double {
        let k2 = 2 * (2 - q), a = k2 + 2 * w * w, c = w * w * (w * w - 2 * q)
        let s2 = (-a + (a * a - 4 * c).squareRoot()) / 2

        return s2 > 0 ? s2.squareRoot() : 0
    }

    /// --mritest: one mode, k = 2π/L_z, seeded in v_x and v_y; its growth measured from the rms of B_x
    static func test(dev: MTLDevice) {
        for (vA, nz) in [(0.154, 64), (0.10, 64), (0.154, 32)] {
            let Lz = 1.0, k = 2 * Double.pi / Lz

            guard let box = try? MHDBox(dev: dev, n: (8, 8, nz), L: (Lz / 8, Lz / 8, Lz)) else {
                print("mritest: could not build")
                return
            }

            let c = box.cells

            for kk in 0..<nz { for j in 0..<8 { for i in 0..<8 {
                let x = box.x(i), z = box.z(kk), eps = 1e-4
                c[(kk * 8 + j) * 8 + i] = SIMD8<Float>(1, Float(eps * sin(k * z)), Float(-box.q * x + eps * cos(k * z)), 0, 0, 0, Float(vA), 0)
            } } }

            var ts: [Double] = [], ls: [Double] = []

            for s in 1...24 {
                box.advance(by: 0.5)

                if s >= 8 {
                    ts.append(box.t)
                    ls.append(log(box.rms(4)))
                }
            }

            // least squares slope of ln B_x against t
            let mt = ts.reduce(0, +) / Double(ts.count), ml = ls.reduce(0, +) / Double(ls.count)
            var sxy = 0.0, sxx = 0.0

            for (t, l) in zip(ts, ls) {
                let a: Double = t - mt, b: Double = l - ml

                sxy += a * b
                sxx += a * a
            }

            let slope = sxy / sxx
            let want = growth(kvA: k * vA)

            print(String(format: "mritest: v_A %.3f, %d cells a wavelength: grows at %.3f Ω, Balbus & Hawley give %.3f Ω (%+.1f%%); |∇·B| dx/|B| %.1e",
                         vA, nz, slope, want, 100 * (slope / want - 1), box.divB()))
        }
    }

    /// --mriturb: a box 1 × 4 × 1 H, 32 cells an H, a net vertical field (β = 400) and 1% velocity noise, left to go turbulent. The overall
    /// stress depends on the resolution and the box in the published runs; what they agree on are its ratios: Maxwell over Reynolds
    /// ≈ 3–4 (Hawley, Gammie & Balbus 1995), and the Maxwell stress over the magnetic pressure, α_mag = −B_xB_y/(B²/2) ≈ 0.4–0.5
    /// (Hawley, Guan & Krolik 2011)
    static func turbulence(dev: MTLDevice, orbits: Double) {
        let n = (32, 128, 32), vA = (2.0 / 400.0).squareRoot()

        guard let box = try? MHDBox(dev: dev, n: n, L: (1, 4, 1)) else {
            print("mriturb: could not build")
            return
        }
        if let v = Env.double("BH_VAMAX") { box.vAmax = v }

        var seed: UInt64 = 12345

        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5
        }

        let c = box.cells

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            c[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1, 0.02 * rnd(), Float(-box.q * box.x(i)) + 0.02 * rnd(), 0.02 * rnd(), 0, 0, Float(vA), 0)
        } } }

        let N = Double(n.0 * n.1 * n.2), orbit = 2 * Double.pi
        var sums = [Double](repeating: 0, count: 4), count = 0

        print("  orbit   α_Maxwell   α_Reynolds   B²/2")

        while box.t < orbits * orbit {
            box.advance(by: 0.25 * orbit)

            let u = box.cells
            var mx = 0.0, re = 0.0, pb = 0.0

            for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
                let v = u[(k * n.1 + j) * n.0 + i], d = Double(v[0]), vx = Double(v[1]) / d, dvy = Double(v[2]) / d + box.q * box.x(i)
                let bx = Double(v[4]), by = Double(v[5]), bz = Double(v[6])

                mx -= bx * by
                re += d * vx * dvy
                pb += 0.5 * (bx * bx + by * by + bz * bz)
            } } }

            // (over P₀ = ρ₀c_s² = 1)
            mx /= N
            re /= N
            pb /= N

            let o = box.t / orbit

            if Int((o * 4).rounded()) % 4 == 0 {
                var dmin: Float = 1e9, vmax = 0.0
                for i in 0..<Int(N) { dmin = min(dmin, u[i][0]) }

                vmax = box.maxSpeed()
                var mass = 0.0
                for i in 0..<Int(N) { mass += Double(u[i][0]) }

                print(String(format: "  %5.1f   %9.4f   %10.4f   %.4f   steps %d  gpu %.1f s  ρmin %.2e  max speed %.1f  mass %+.2f%%", o, mx, re, pb, box.stepsTaken, box.gpuTime, dmin, vmax, 100 * (mass / N - 1)))
            }

            if !mx.isFinite {
                print("mriturb: blew up")
                return
            }

            if o > 10 {
                sums[0] += mx
                sums[1] += re
                sums[2] += pb
                count += 1
            }
        }
        guard count > 0 else { return }

        let m = sums[0] / Double(count), r = sums[1] / Double(count), b = sums[2] / Double(count)
        print(String(format: "mriturb: after 10 orbits, mean α = %.4f (Maxwell %.4f, Reynolds %.4f): Maxwell/Reynolds %.1f (published ≈ 3–4), α_mag = %.2f (≈ 0.4–0.5)", m + r, m, r, m / r, m / b))
    }

    /// --mribench: GPU time per step (two stages) on the --mriturb box, a turbulent state, in cell updates a second
    static func bench(dev: MTLDevice) {
        let n = (32, 128, 32)
        guard let box = try? MHDBox(dev: dev, n: n, L: (1, 4, 1)) else { return }

        var seed: UInt64 = 7

        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5
        }

        let c = box.cells

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            c[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1 + 0.2 * rnd(), 0.3 * rnd(), Float(-box.q * box.x(i)) + 0.3 * rnd(), 0.3 * rnd(), 0.3 * rnd(), 0.3 * rnd(), 0.07 + 0.3 * rnd(), 0)
        } } }

        box.chunkTimed(dt: 1e-4, steps: 20)
        var ts: [Double] = []
        for _ in 0..<5 { ts.append(box.chunkTimed(dt: 1e-4, steps: 200) / 200) }

        ts.sort()
        let m = ts[2]
        print(String(format: "mribench: %.3f ms a step, %.0f M cell updates a second", 1e3 * m, Double(n.0 * n.1 * n.2) / m / 1e6))
    }

    @discardableResult func chunkTimed(dt: Double, steps: Int) -> Double {
        let dmin = min(L.0 / Double(n.0), L.1 / Double(n.1), L.2 / Double(n.2))
        return chunk(dt: dt, steps: steps, cfl: 0.3, dmin: dmin)
    }
}
