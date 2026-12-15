// A 3-D magnetised gas, step 4: a global ring of the inner disc, in cylinders (r, φ, z), around the hole (Paczyński–Wiita gravity,
// Φ = −M/(r − 2M), whose orbits have the Kerr a = 0 ISCO at 6 M). Unstratified (z periodic, no vertical gravity) and isothermal, the
// standard global set-up for the MRI (Hawley 2001; Sorathia et al. 2012). Opt-in, a test (--mridisc) for now.
//
// The same scheme as MHDBox (MC-limited finite volumes, Rusanov fluxes, Heun's steps, mixed GLM cleaning, the magnetisation floor), in
// cylinders. The fluxes through r faces are weighted by the faces' areas: r for ρ, ρv_r, ρv_z, B_z and ψ; r² for ρv_φ, so angular
// momentum is kept to rounding; 1 for B_r (ψ's gradient) and B_φ (∂E_z/∂r has no r in it). Sources: the radial momentum's
// (ρv_φ² − B_φ² + P)/r and gravity. Units: G = M = c = 1.
import Foundation
import Metal

final class MHDDisc {
    struct D {
        var n: SIMD4<Int32>
        var g: SIMD4<Float>
        var dt: Float, cs: Float, ch: Float, alpha: Float
        var stage: Int32, va2: Float, bz0: Float, zone: Float
        var fargo: Float = 0, pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
    }

    let queue: MTLCommandQueue, rowMeanK: MTLComputePipelineState, mapK: MTLComputePipelineState, means: MTLBuffer, step: MTLComputePipelineState, shift: MTLComputePipelineState, rateK: MTLComputePipelineState, best: MTLBuffer
    var lastRate = 0.0, wall = 0.0, gpu = 0.0, stepTime = 0.0, inFlight = false, lastMs = 0.0, lastK = 10   // lastMs: the latest batch's GPU time (the app's frame budget counts it)
    static let cpuRate = Env.isSet("BH_CPURATE")
    static let hlldOn = Env.isSet("BH_HLLD")   // (the Riemann solver: HLLD, or Rusanov)
    var fargo = !Env.isSet("BH_NOFARGO")
    var strat = false   // vertical gravity (a stratified disc)
    var thick = false   // the radio view's thick flow (forApp), not the thin ring
    var steady = false  // (stratified) the steady accretion disc's profile, ρ₀ ∝ r^−3, not a flat one (step 32)
    let n: (Int, Int, Int), r0: Double, dr: Double, dphi: Double, dz: Double, cs: Double
    var buf: [MTLBuffer], cur = 0, t = 0.0, steps = 0, vAmax = 10.0, bz0 = 0.0, zone = 1.0   // (zone: the damping zones' width, M)

    /// Its Metal code (Resources/Gas3D/disc.metal), compiled on its own: it shares nothing with the renderer's shaders
    static var source: String { get throws { try String(contentsOf: resource("Gas3D").appendingPathComponent("disc.metal"), encoding: .utf8) } }

    init(dev: MTLDevice, n: (Int, Int, Int), r: (Double, Double), wedge: Double, Lz: Double, cs: Double) throws {
        queue = dev.makeCommandQueue()!
        self.n = n
        self.cs = cs
        r0 = r.0
        dr = (r.1 - r.0) / Double(n.0)
        dphi = wedge / Double(n.1)
        dz = Lz / Double(n.2)

        let lib = try dev.makeLibrary(source: MHDDisc.source, options: nil)

        step = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discStep")!)
        shift = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discShift")!)
        rateK = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discRate")!)
        rowMeanK = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discRowMean")!)
        mapK = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discMap")!)
        means = dev.makeBuffer(length: n.0 * 20, options: .storageModePrivate)!   // (per ring: ρ, v_φ, |B| rms, and ρ's and |B| rms's long-run means)
        best = dev.makeBuffer(length: 4, options: .storageModeShared)!
        buf = (0..<3).map { _ in dev.makeBuffer(length: n.0 * n.1 * n.2 * 32, options: .storageModeShared)! }
    }

    var cells: UnsafeMutablePointer<SIMD8<Float>> { buf[cur].contents().bindMemory(to: SIMD8<Float>.self, capacity: n.0 * n.1 * n.2) }
    func r(_ i: Int) -> Double { r0 + (Double(i) + 0.5) * dr }

    static let warmOrbitsThick = 8.0   // (β = 1600: the MRI peaks at orbits 5–9, step 30)
    static let warmOrbits = 3.5   // (β = 400: the MRI peaks an orbit later than at 80)   // the app gives it twice the budget until it's this many orbits (at r = 10) in

    // The warmed-up state on disk (step 50): the ring is the same from its seed every time, so the app keeps it once past its
    // warm-up and starts from it after, not from the quiet disc (the thick ring's 8 orbits took ~5 minutes of the app's budget).
    // Keyed by thin/thick, the grid and this version: bump it whenever the ring's physics or set-up changes. BH_NOSTATE: off
    static let stateVersion = 50
    var saved = false
    var stateURL: URL? {
        guard !Env.isSet("BH_NOSTATE"),
              let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Black Hole") else { return nil }
        let beta = Env.string("BH_THICKBETA").map { "-b\($0)" } ?? ""   // (a ring started with another field is another ring)
        return dir.appendingPathComponent("gas3d-\(thick ? "thick" : "thin")\(thick ? beta : "")-\(n.0)x\(n.1)x\(n.2)-v\(MHDDisc.stateVersion).bin")
    }

    func saveState() {
        guard !inFlight, !saved, let url = stateURL else { return }

        saved = true
        var tt = t, d = Data(bytes: &tt, count: 8)

        d.append(Data(bytes: buf[cur].contents(), count: buf[cur].length))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }

    @discardableResult func loadState() -> Bool {
        guard !inFlight, let url = stateURL, let d = try? Data(contentsOf: url), d.count == 8 + buf[cur].length else { return false }

        d.withUnsafeBytes { raw in
            t = raw.load(as: Double.self)
            buf[cur].contents().copyMemory(from: raw.baseAddress! + 8, byteCount: buf[cur].length)
        }

        saved = true
        lastRate = 0
        return t.isFinite
    }

    var warm: Bool { t >= (thick ? MHDDisc.warmOrbitsThick : MHDDisc.warmOrbits) * 2 * Double.pi / MHDDisc.omega(10) }
    static func omega(_ r: Double) -> Double { 1 / (r.squareRoot() * (r - 2)) }   // (Paczyński–Wiita: v_φ² = r/(r − 2)²)

    /// the fastest signal crossing a cell, per unit time, over the grid
    func maxRate() -> Double {
        var m = 0.0
        let u = cells

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let c = u[(k * n.1 + j) * n.0 + i], d = Double(max(c[0], 1e-6))
            let b2: Double = Double(c[4] * c[4] + c[5] * c[5] + c[6] * c[6]) / d, f = (cs * cs + b2).squareRoot()
            let vk: Double = fargo ? r(i) * MHDDisc.omega(r(i)) : 0
            let a: Double = (abs(Double(c[1])) / d + f) / dr, b: Double = (abs(Double(c[2]) / d - vk) + f) / (r(i) * dphi), e: Double = (abs(Double(c[3])) / d + f) / dz

            m = max(m, a + b + e)   // (an unsplit scheme: the three directions' Courant numbers add)
        } } }

        return m
    }

    /// count steps of dt, then (unless BH_CPURATE) the GPU's scan for the next step's rate into `best`
    // the step kernels' threadgroup (BH_TG "x,y,z" to try others; x runs along r, the cells' fastest index)
    static let group: MTLSize = {
        let v = Env.string("BH_TG")?.split(separator: ",").compactMap { Int($0) } ?? []
        return v.count == 3 ? MTLSize(width: v[0], height: v[1], depth: v[2]) : MTLSize(width: 8, height: 8, depth: 4)
    }()

    func encode(_ e: MTLComputeCommandEncoder, count: Int, dt: Double, cfl: Double, hmin: Double) {
        e.setComputePipelineState(step)

        var p = D(n: SIMD4(Int32(n.0), Int32(n.1), Int32(n.2), 0), g: SIMD4(Float(r0), Float(dr), Float(dphi), Float(dz)), dt: Float(dt), cs: Float(cs),
                  ch: Float(cfl * hmin / dt), alpha: 0.4, stage: 0, va2: Float(vAmax * vAmax * cs * cs), bz0: Float(bz0), zone: Float(zone), fargo: fargo ? 1 : 0, pad0: MHDDisc.hlldOn ? 1 : 0, pad1: strat ? 1 : 0, pad2: steady && strat ? 1 : 0)
        let g = MTLSize(width: n.0, height: n.1, depth: n.2), tg = MHDDisc.group

        for _ in 0..<count {
            let (a, b, c) = (cur, (cur + 1) % 3, (cur + 2) % 3)

            p.stage = 0
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0)
            e.setBuffer(buf[a], offset: 0, index: 1)
            e.setBuffer(buf[a], offset: 0, index: 2)
            e.setBuffer(buf[b], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            p.stage = 1
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0)
            e.setBuffer(buf[b], offset: 0, index: 1)
            e.setBuffer(buf[a], offset: 0, index: 2)
            e.setBuffer(buf[c], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            cur = c

            if fargo {   // (into a, free now: it was only the stages' base)
                e.setComputePipelineState(shift)
                e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0)
                e.setBuffer(buf[c], offset: 0, index: 1)
                e.setBuffer(buf[a], offset: 0, index: 3)
                e.dispatchThreads(g, threadsPerThreadgroup: tg)
                e.setComputePipelineState(step)
                cur = a
            }

            t += dt
            steps += 1
        }

        if !MHDDisc.cpuRate {   // (the next chunk's rate, worked out on the GPU as this one's last pass)
            best.contents().storeBytes(of: UInt32(0), as: UInt32.self)
            e.setComputePipelineState(rateK)
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0)
            e.setBuffer(buf[cur], offset: 0, index: 1)
            e.setBuffer(best, offset: 0, index: 4)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
        }
    }

    /// For the app: queue one batch of steps without waiting, sized to about `budget` seconds of GPU time from the last finished
    /// batch's own time per step (10 steps the first time), the step from the last finished batch's rate scan. Returns false while the
    /// previous batch is still running (nothing queued: the gas then runs slower, the frame isn't held)
    var lastMapT = -Double.infinity   // (the disc time of the last map: for the long-run mean's weight)

    @discardableResult func tick(budget: Double, cfl: Double = 0.3, map: MTLTexture? = nil, fieldMap: MTLTexture? = nil) -> Bool {
        guard !inFlight, t.isFinite else { return false }

        if let map {   // (the finished state, into the picture's map, first: the steps then overwrite the buffers)
            let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
            var p = D(n: SIMD4(Int32(n.0), Int32(n.1), Int32(n.2), 0), g: SIMD4(Float(r0), Float(dr), Float(dphi), Float(dz)), dt: 0, cs: Float(cs), ch: 0, alpha: 0, stage: 0, va2: 0, bz0: 0, zone: 0, fargo: 0, pad0: 0)

            // (the long-run mean's weight: τ = 5 orbits at R = 10; 1 on the first map)
            p.alpha = lastMapT.isFinite ? Float(min(1, max(0, t - lastMapT) / (5 * 2 * Double.pi / MHDDisc.omega(10)))) : 1
            lastMapT = t
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0)
            e.setBuffer(buf[cur], offset: 0, index: 1)
            e.setBuffer(means, offset: 0, index: 4)
            e.setComputePipelineState(rowMeanK)
            e.dispatchThreads(MTLSize(width: n.0, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            e.setComputePipelineState(mapK)
            e.setTexture(map, index: 0)
            e.setTexture(fieldMap ?? map, index: 1)
            e.dispatchThreads(MTLSize(width: map.width, height: map.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            e.endEncoding()
            cb.commit()
        }

        let rate = lastRate == 0 ? maxRate() : lastRate

        guard rate.isFinite, rate > 0 else {
            t = .infinity
            return false
        }

        // (the time a step smoothed over batches, and a batch at most twice the last: the GPU is shared, and one batch that ran
        // unusually fast would otherwise size the next far past the budget)
        let k = stepTime > 0 ? min(max(Int(budget / stepTime), 1), 64, 2 * lastK) : 10, dt = cfl / rate
        lastK = k
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!

        encode(e, count: k, dt: dt, cfl: cfl, hmin: min(dr, r0 * dphi, dz))
        e.endEncoding()
        inFlight = true
        cb.addCompletedHandler { [self] cb in
            let g = cb.gpuEndTime - cb.gpuStartTime
            DispatchQueue.main.async { [self] in
                stepTime = stepTime > 0 ? 0.7 * stepTime + 0.3 * g / Double(k) : g / Double(k)
                gpu += g
                lastMs = g * 1e3
                lastRate = Double(Float(bitPattern: best.contents().load(as: UInt32.self)))
                inFlight = false
            }
        }

        cb.commit()
        return true
    }

    func advance(by span: Double, cfl: Double = 0.3) {
        let end = t + span, hmin = min(dr, r0 * dphi, dz)

        while t < end - 1e-9 {
            let rate = MHDDisc.cpuRate || lastRate == 0 ? maxRate() : lastRate

            if Env.isSet("BH_DBG") {
                let u = cells
                var best = [Float](repeating: 0, count: 8), wh = [(Int, Int, Int)](repeating: (0, 0, 0), count: 8)

                for k in 0..<n.2 {
                    for j in 0..<n.1 {
                        for i in 0..<n.0 {
                            let c = u[(k * n.1 + j) * n.0 + i]

                            for m in 0..<8 {
                                var v = abs(c[m])
                                if m == 2 { v = abs(c[2] / c[0] - Float(r(i) * MHDDisc.omega(r(i)))) }
                                if m == 0 { v = abs(c[0] - 1) }

                                if !(v <= best[m]) {
                                    best[m] = v.isFinite ? v : .infinity
                                    wh[m] = (i, j, k)
                                }
                            }
                        }
                    }
                }

                print("dbg t \(t) steps \(steps) rate \(rate):", (0..<8).map { String(format: "%.2e@%d,%d,%d", best[$0], wh[$0].0, wh[$0].1, wh[$0].2) }.joined(separator: " "))
            }

            guard rate.isFinite, rate > 0 else {
                print(String(format: "mridisc: the gas went bad at t = %.1f (after %d steps)", t, steps))
                t = .infinity
                return
            }

            let dt0 = cfl / rate, left = end - t, k = max(Int((left / dt0).rounded(.up)), 1), dt = left / Double(k)
            let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!

            encode(e, count: min(k, Env.int("BH_CHUNK") ?? 10), dt: dt, cfl: cfl, hmin: hmin)   // (the step rechecked every 10: as the MRI saturates the speeds jump ~10% within 20 steps)
            let w0 = Date()

            e.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            wall += Date().timeIntervalSince(w0)
            gpu += cb.gpuEndTime - cb.gpuStartTime
            if !MHDDisc.cpuRate { lastRate = Double(Float(bitPattern: best.contents().load(as: UInt32.self))) }
        }
    }

    /// rms of component c over the cells with r in [a, b]
    func rms(_ c: Int, _ a: Double, _ b: Double) -> Double {
        var s = 0.0, m = 0
        let u = cells

        for k in 0..<n.2 {
            for j in 0..<n.1 {
                for i in 0..<n.0 where r(i) >= a && r(i) <= b {
                    let v = Double(u[(k * n.1 + j) * n.0 + i][c])

                    s += v * v
                    m += 1
                }
            }
        }

        return (s / Double(max(m, 1))).squareRoot()
    }

    /// --mridisc: r 6–18 M, a quarter of the orbit, 1 H high at r = 10 (h = H/r = 0.1), 96 × 64 × 32; uniform density on circular
    /// orbits (an exact equilibrium: no pressure gradient), a uniform vertical field (v_A = 0.158 c_s: the fastest mode at r = 10 spans
    /// the height, 32 cells), velocity noise of 10⁻⁶ c_s. The MRI's growth in
    /// B_r at r = 10 against Balbus & Hawley's rate for this gravity's shear, q = −dlnΩ/dlnr = 1/2 + r/(r − 2) = 1.75 there
    static func test(dev: MTLDevice) {
        let rT = 10.0, om = omega(rT), cs = 0.1 * rT * om, Lz = cs / om, vA = Env.double("BH_DISCVA").map { $0 * cs } ?? 0.158 * cs, q = 0.5 + rT / (rT - 2)
        let n = (96, 64, 32)

        guard let disc = try? MHDDisc(dev: dev, n: n, r: (6, 18), wedge: Double.pi / 2, Lz: Lz, cs: cs) else {
            print("mridisc: could not build")
            return
        }

        var seed: UInt64 = 99

        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5
        }

        disc.bz0 = vA
        if let z = Env.double("BH_ZONE") { disc.zone = z }

        let u = disc.cells, eps = 1e-4 * cs, kz = 2 * Double.pi / Lz   // (well above float32's rounding of B_z, ~10⁻⁷ of it)

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i)

            // one mode, k = 2π/L_z (as in the box test: v_r ∝ sin kz, δv_φ ∝ cos kz), so each radius grows at its own rate from the start
            let z = (Double(k) + 0.5) * Lz / Double(n.2)

            _ = rnd()

            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1, Float(eps * sin(kz * z)), Float(r * omega(r) + eps * cos(kz * z)), 0, 0, 0, Float(vA), 0)
        } } }

        let orbit = 2 * Double.pi / om
        _ = q

        let rs = [8.0, 10.0, 12.0, 14.0], clock = Date()
        var ts: [Double] = [], bs: [[Double]] = [], firstOrbit = 0

        while disc.t < 2.5 * orbit {
            disc.advance(by: orbit / 32)
            let b = ([rs[0] - 1.5] + rs).map { disc.rms(4, $0 - 0.2, $0 + 0.2) }

            if !b[2].isFinite {
                print("mridisc: blew up")
                return
            }

            ts.append(disc.t)
            bs.append(b)
            if firstOrbit == 0 && disc.t >= orbit - 1e-6 { firstOrbit = disc.steps }
        }

        // each radius in its own linear stage: from 3× its first value to 5% of B_z, and before the turbulence from further in
        // (B_r > 10% of B_z one band inside) reaches it
        for (n, r) in rs.enumerated() {
            let o = omega(r), qr = 0.5 + r / (r - 2)
            let want = MHDBox.growth(kvA: kz * vA / o, q: qr)   // (the seeded mode's own rate, at this radius's Ω and shear)
            var xs: [Double] = [], ys: [Double] = []

            for (t, b) in zip(ts, bs) {
                if b[n] > 0.1 * vA { break }

                if b[n + 1] > 3 * bs[0][n + 1] && b[n + 1] < 0.05 * vA {
                    xs.append(t)
                    ys.append(log(b[n + 1]))
                }
            }

            guard xs.count >= 3 else {
                print(String(format: "mridisc: r = %.1f: no clean linear stage", r))
                continue
            }

            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            var sxy = 0.0, sxx = 0.0

            for (x, y) in zip(xs, ys) {
                let a: Double = x - mx, c: Double = y - my

                sxy += a * c
                sxx += a * a
            }

            let got = sxy / sxx / o
            print(String(format: "mridisc: r = %4.1f (q %.2f): B_r grows at %.3f Ω over %d points; Balbus & Hawley for this mode: %.3f Ω (%+.1f%%)",
                         r, qr, got, xs.count, want, 100 * (got / want - 1)))
        }

        print(String(format: "mridisc: %d steps (%d in the first orbit, quiet; %d after), %.1f s", disc.steps, firstOrbit, disc.steps - firstOrbit, Date().timeIntervalSince(clock)))
    }

    /// --mridiscturb [--orbits N]: the --mridisc ring seeded with 10⁻³ c_s noise and left to go turbulent; then, in radial bands clear
    /// of the damping zones, averaged over φ, z and time (after orbit 3 of r = 10): the Maxwell stress −B_rB_φ and the Reynolds stress
    /// ρv_r δv_φ (δv_φ from the ring's own mean at that r and z), each over the pressure, and α_mag = −B_rB_φ/(B²/2). Global
    /// unstratified net-flux runs give α_mag ≈ 0.4 once resolved and Maxwell/Reynolds ≈ 3–4 (Sorathia et al. 2012; Hawley, Guan &
    /// Krolik 2011)
    static func turbulence(dev: MTLDevice, orbits: Double) {
        // (BH_STRAT: vertical gravity, ±2H high, as Davis, Stone & Pessah 2010 (periodic in z); 64 heights unless BH_GRID says)
        // (BH_THICK h: a thick flow, H/r = h at r = 10, stratified, the full gravity; as for the hot flows of the radio view)
        let thick = Env.double("BH_THICK")
        let strat = Env.isSet("BH_STRAT") || thick != nil
        let rT = 10.0, om = omega(rT), cs = (thick ?? 0.1) * rT * om, Lz = (strat ? 4 : 1) * cs / om
        let beta = Env.double("BH_BETA") ?? 80, vA = (2 / beta).squareRoot() * cs   // (β = 2c_s²/v_A²; 80 by default)

        // (BH_GRID "nr,nφ,nz": the cells' shape; the default, 96 × 64 × 32, is H/8 × ~H/4 × H/32 at r = 10)
        // (BH_WEDGE: how much of the orbit, in quarters (1 by default); the cells around it scale with it, so their shape stays)
        let wq = Env.int("BH_WEDGE") ?? 1
        let g = (Env.string("BH_GRID") ?? (strat ? "96,64,64" : "96,64,32")).split(separator: ",").compactMap { Int($0) }, n = (g[0], g[1] * wq, g[2])

        print("mridiscturb: grid \(n.0) × \(n.1) × \(n.2), β = \(beta)")
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (Env.double("BH_RIN") ?? 6, 18), wedge: Double.pi / 2 * Double(wq), Lz: Lz, cs: cs) else { return }

        let steady = strat && Env.isSet("BH_STEADY")
        if let v = Env.double("BH_VAMAX") { disc.vAmax = v }

        disc.bz0 = vA
        disc.strat = strat
        disc.steady = steady
        if let z = Env.double("BH_ZONE") { disc.zone = z }

        var seed: UInt64 = 5

        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5
        }

        let u = disc.cells, eps = Float((Env.double("BH_SEED") ?? 1e-3) * cs)
        func zc(_ k: Int) -> Double { (Double(k) + 0.5) * Lz / Double(n.2) - 0.5 * Lz }

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i), z = zc(k), d = (steady ? pow(r / 10, -3) : 1) * (strat ? exp(-(1 / (r - 2) - 1 / ((r * r + z * z).squareRoot() - 2)) / (cs * cs)) : 1)
            let vp = steady ? max(r / ((r - 2) * (r - 2)) - 3 * cs * cs, 1e-12).squareRoot() : r * omega(r), bz = steady ? vA * pow(r / 10, -1.5) : vA

            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(Float(d), Float(d) * eps * rnd(), Float(d * vp) + Float(d) * eps * rnd(), Float(d) * eps * rnd(), 0, 0, Float(bz), 0)
        } } }

        var strictSum = [0.0, 0.0, 0.0]
        var midB = 0.0, midP = 0.0, topB = 0.0, topP = 0.0   // (stratified: magnetic against gas pressure, |z| < H and |z| > 1.5H, r 9.5–12)
        let bands: [(Double, Double)] = [(7.5, 9.5), (9.5, 12), (12, 15.5)], orbit = 2 * Double.pi / om
        var prof0: [Double] = []   // (BH_MASSPROF: bins r 6–7 | 7–7.5 | 7.5–9.5 | 9.5–12 | 12–15.5 | 15.5–17 | 17–18)
        var sums = [[Double]](repeating: [0, 0, 0, 0], count: 3), samples = 0, clock = Date(), mass0 = 0.0   // (mass: r 9.5–12, against its first sample; ⟨B_z⟩ there, over the start's)

        print("  orbit    α_Maxwell (3 bands: r 7.5–9.5, 9.5–12, 12–15.5)     α_Reynolds")

        while disc.t < orbits * orbit {
            disc.advance(by: orbit / 8)

            if disc.t > 1e300 {
                print("mridiscturb: went bad")
                return
            }

            let c = disc.cells
            var now = [[Double]](repeating: [0, 0, 0, 0], count: 3), strict = [0.0, 0.0, 0.0], bzSum = 0.0, cnt = 0.0

            for i in 0..<n.0 {
                let r = disc.r(i)
                guard let b = bands.firstIndex(where: { r >= $0.0 && r < $0.1 }) else { continue }

                for k in 0..<n.2 {
                    var mv = 0.0, mr = 0.0

                    for j in 0..<n.1 {
                        let x = c[(k * n.1 + j) * n.0 + i]

                        mv += Double(x[2] / x[0])
                        mr += Double(x[1] / x[0])
                    }

                    mv /= Double(n.1)
                    mr /= Double(n.1)

                    for j in 0..<n.1 {
                        let x = c[(k * n.1 + j) * n.0 + i], d = Double(x[0]), br = Double(x[4]), bp = Double(x[5]), bz = Double(x[6])

                        now[b][0] -= br * bp
                        now[b][1] += d * Double(x[1]) / d * (Double(x[2]) / d - mv)
                        strict[b] += d * (Double(x[1]) / d - mr) * (Double(x[2]) / d - mv)   // (ρ δv_r δv_φ: both means taken out)
                        now[b][2] += cs * cs * d
                        now[b][3] += 0.5 * (br * br + bp * bp + bz * bz)

                        if b == 1 {
                            bzSum += bz
                            cnt += 1
                        }

                        if strat && b == 1 && disc.t / orbit > 3 {
                            let z = abs(zc(k)) * om / cs

                            if z < 1 {
                                midB += 0.5 * (br * br + bp * bp + bz * bz)
                                midP += cs * cs * d
                            } else if z > 1.5 {
                                topB += 0.5 * (br * br + bp * bp + bz * bz)
                                topP += cs * cs * d
                            }
                        }
                    }
                }
            }

            let o = disc.t / orbit
            if mass0 == 0 { mass0 = now[1][2] }

            if Env.isSet("BH_MASSPROF"), Int((o * 8).rounded()) % 32 == 0 || prof0.isEmpty {
                // (the gas mass by radius, each bin over its own at the start, and the whole ring's: where the gas goes)
                let edges = [6.0, 7.0, 7.5, 9.5, 12, 15.5, 17, 18.01]
                var m = [Double](repeating: 0, count: edges.count - 1)

                for k in 0..<n.2 {
                    for j in 0..<n.1 {
                        for i in 0..<n.0 {
                            let r = disc.r(i)
                            if let b = (0..<m.count).first(where: { r >= edges[$0] && r < edges[$0 + 1] }) { m[b] += Double(c[(k * n.1 + j) * n.0 + i][0]) * r }
                        }
                    }
                }
                if prof0.isEmpty { prof0 = m }

                print(String(format: "  mass %5.1f orbits:", o), zip(m, prof0).map { String(format: "%.2f", $0 / $1) }.joined(separator: " "), String(format: " total %.2f", m.reduce(0, +) / prof0.reduce(0, +)))
            }

            if Int((o * 8).rounded()) % 8 == 0 {
                print(String(format: "  %5.1f    %7.4f %7.4f %7.4f        %7.4f %7.4f %7.4f     mass %.2f  β %.1f  ⟨B_z⟩ %.2f", o, now[0][0] / now[0][2], now[1][0] / now[1][2], now[2][0] / now[2][2],
                             now[0][1] / now[0][2], now[1][1] / now[1][2], now[2][1] / now[2][2], now[1][2] / mass0, now[1][2] / max(now[1][3], 1e-30), bzSum / max(cnt, 1) / vA))
            }

            if o > Env.double("BH_AVGFROM") ?? 3 {
                for b in 0..<3 {
                    for m in 0..<4 { sums[b][m] += now[b][m] }

                    strictSum[b] += strict[b]
                }

                samples += 1
            }
        }
        guard samples > 0 else { return }

        print("mridiscturb: Maxwell/Reynolds with ρ δv_r δv_φ (both means out):", (0..<3).map { String(format: "%.1f", sums[$0][0] / max(strictSum[$0], 1e-30)) }.joined(separator: ", "))
        if strat && midB > 0 && topB > 0 { print(String(format: "mridiscturb: β (gas over magnetic pressure), r 9.5–12, orbits 3+: |z| < H %.1f, |z| > 1.5H %.2f", midP / midB, topP / topB)) }

        for (b, band) in bands.enumerated() {
            let m = sums[b][0] / sums[b][2], r = sums[b][1] / sums[b][2]
            print(String(format: "mridiscturb: r %.1f–%.1f: α = %.3f (Maxwell %.3f, Reynolds %.3f): Maxwell/Reynolds %.1f (≈ 3–4), α_mag = %.2f (≈ 0.4)",
                         band.0, band.1, m + r, m, r, m / r, sums[b][0] / sums[b][3]))
        }

        print(String(format: "mridiscturb: %d steps, %.1f s (%.1f s waiting on the GPU)", disc.steps, Date().timeIntervalSince(clock), disc.wall))
        clock = Date()
    }

    /// --mridiscbench: GPU time a step on the turbulent ring's grid (a few orbits in, so the field and flow are turbulent), 5 runs of
    /// 100 steps at a fixed dt, median
    static func bench(dev: MTLDevice) {
        let rT = 10.0, om = omega(rT), cs = 0.1 * rT * om, Lz = cs / om, vA = 0.158 * cs, n = (96, 64, 32)
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (6, 18), wedge: Double.pi / 2, Lz: Lz, cs: cs) else { return }

        disc.bz0 = vA
        var seed: UInt64 = 5

        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5
        }

        let u = disc.cells

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i)
            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1, Float(1e-3 * cs) * rnd(), Float(r * omega(r)) + Float(1e-3 * cs) * rnd(), Float(1e-3 * cs) * rnd(), 0, 0, Float(vA), 0)
        } } }

        disc.advance(by: 3 * 2 * Double.pi / om)
        var ts: [Double] = []

        for _ in 0..<5 {
            let g0 = disc.gpu
            let t0 = disc.t

            disc.advance(by: 0.05 * 100)
            _ = t0
            ts.append((disc.gpu - g0))
        }

        ts.sort()
        print(String(format: "mridiscbench: %.3f ms of GPU an M of simulated time (median of 5), %d steps in all", ts[2] / 5 * 1e3, disc.steps))
    }

    /// --mriticks: the app's way, 60 frames a second, each queuing about 4 ms of GPU (BH_BUDGET ms) without waiting: simulated M per
    /// second of wall time and GPU per frame, on the turbulent ring (3 orbits in first, the blocking way)
    static func ticks(dev: MTLDevice) {
        // (the app's own ring, MHDDisc.forApp: stratified unless BH_DEEPFLAT; advanced 4 orbits first, so past its growth)
        let om = omega(10.0)
        guard let disc = forApp(dev: dev, thick: Env.isSet("BH_THICKTICK")) else { return }   // (BH_THICKTICK: the radio view's thick ring)

        let s0 = disc.steps
        disc.advance(by: 4 * 2 * Double.pi / om)

        do {   // what sets the step: the largest Courant rate in each direction, and which speed it comes from (in units of c_s)
            let c = disc.cells, n = disc.n, cs = disc.cs, dr = disc.dr, dphi = disc.dphi, dz = disc.dz
            var best = [(0.0, ""), (0.0, ""), (0.0, "")]

            for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
                let x = c[(k * n.1 + j) * n.0 + i], d = Double(max(x[0], 1e-6)), r = disc.r(i), b2 = Double(x[4] * x[4] + x[5] * x[5] + x[6] * x[6])
                let va = (b2 / d).squareRoot(), f = (cs * cs + b2 / d).squareRoot(), vk = r.squareRoot() / (r - 2)
                let v = [Double(x[1]) / d, Double(x[2]) / d - vk, Double(x[3]) / d], h = [dr, r * dphi, dz]

                for a in 0..<3 {
                    let rate = (abs(v[a]) + f) / h[a]
                    if rate > best[a].0 { best[a] = (rate, String(format: "|v| %.1f, v_A %.1f, ρ %.2g, z/H %.1f at r %.1f", abs(v[a]) / cs, va / cs, d, (Double(k) + 0.5 - Double(n.2) / 2) * dz * omega(r) / cs, r)) }
                }
            } } }
            for (a, nm) in ["r", "φ", "z"].enumerated() { print(String(format: "mriticks: fastest %@ rate %.3g (%@)", nm, best[a].0, best[a].1)) }
        }

        let budget = (Env.double("BH_BUDGET") ?? 4) / 1000
        let t0 = disc.t, g0 = disc.gpu, w0 = Date(), st0 = disc.steps
        var frames = 0, queued = 0

        _ = s0

        while Date().timeIntervalSince(w0) < 10 {
            if disc.tick(budget: budget) { queued += 1 }

            frames += 1
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 60))
        }
        while disc.inFlight { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }

        let wall = Date().timeIntervalSince(w0)

        guard disc.t.isFinite else {
            print("mriticks: went bad")
            return
        }

        print(String(format: "mriticks: %.1f M a second (%.2f orbits at r = 10 a minute), %.2f ms of GPU a frame, %d of %d frames queued a batch, %.0f steps a batch",
                     (disc.t - t0) / wall, (disc.t - t0) / wall * 60 / (2 * Double.pi / om), (disc.gpu - g0) / Double(frames) * 1e3, queued, frames,
                     disc.stepTime > 0 ? budget / disc.stepTime : 0))
        print(String(format: "mriticks: %d cells, %.3f ms of GPU a step, %.2f M a step (%d steps a frame on average)", disc.n.0 * disc.n.1 * disc.n.2,
                     (disc.gpu - g0) / Double(max(disc.steps - st0, 1)) * 1e3, (disc.t - t0) / Double(max(disc.steps - st0, 1)), (disc.steps - st0) / max(frames, 1)))
    }

    /// The app's 3-D gas (Settings.deep): the turbulent ring of --mridiscturb (r 6–18 M in Paczyński–Wiita gravity, a quarter of the
    /// orbit, h = 0.1, β = 80), started from weak noise (1% of c_s): turbulent by ~2 orbits at r = 10
    static func forApp(dev: MTLDevice, thick: Bool = false) -> MHDDisc? {
        // stratified (vertical gravity, ±2H, 32 heights: 8 per H; step 25), unless BH_DEEPFLAT: the unstratified slab, 16 heights.
        // thick (step 34, for the radio view's hot flow): H/r = 0.2 at r = 10, β = 1600, 64 heights (16 per H): step 30's thick flow,
        // whose turbulence lasts, where β = 80 or 400 decays
        let flat = !thick && Env.isSet("BH_DEEPFLAT")
        let rT = 10.0, om = omega(rT), h = thick ? 0.2 : 0.1, cs = h * rT * om, Lz = (flat ? 1 : 4) * cs / om
        let beta0 = thick ? (Env.double("BH_THICKBETA") ?? 1600) : 400   // (BH_THICKBETA: the thick ring's start)
        let vA = (2.0 / beta0).squareRoot() * cs   /* β = 400 at the start (step 31): β = 80 blew out 80% of the ring in its first burst */
        let n = (96, 64, Env.int("BH_DEEPNZ") ?? (flat ? 16 : thick ? 64 : 32))
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (6, 18), wedge: Double.pi / 2, Lz: Lz, cs: cs) else { return nil }

        disc.bz0 = vA
        disc.strat = !flat
        disc.thick = thick

        // (the Alfvén-speed ceiling, 3 c_s rather than 10 (step 33): the thin corona above the inner edge, where it binds, set the
        // step; at 3 the ring takes half the steps for the same orbits, its stresses within run-to-run scatter)
        disc.vAmax = 3
        if let v = Env.double("BH_VAMAX") { disc.vAmax = v }

        var seed: UInt64 = 5

        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5
        }

        let u = disc.cells, eps = Float((Env.double("BH_SEED") ?? 1e-2) * cs)   // (1% of c_s: still linear)

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i), z = (Double(k) + 0.5) * Lz / Double(n.2) - 0.5 * Lz, d = flat ? 1 : exp(-(1 / (r - 2) - 1 / ((r * r + z * z).squareRoot() - 2)) / (cs * cs))
            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(Float(d), Float(d) * eps * rnd(), Float(d * r * omega(r)) + Float(d) * eps * rnd(), Float(d) * eps * rnd(), 0, 0, Float(vA), 0)
        } } }

        return disc
    }
}
