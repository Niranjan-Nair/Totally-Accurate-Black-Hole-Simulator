// The gas's 2-D flow: a magnetised fluid on a log-polar grid in the disc's plane, stepped on the GPU (shader: 01-flow.metal).
import Foundation
import simd
import KerrPhysics

/// The fluid grid's step and geometry, as the shader's Flow
struct FlowParams {
    var dt: Float = 0, time: Float = 0, rmin: Float = 0, dl: Float = 0, rh: Float = 0, beta: Float = 0, isco: Float = 0, cs: Float = 0, force: Float = 0, alpha: Float = 0, field: Float = 0, eta: Float = 0, fargo: Float = 0, solver: Float = 0
    var stage: Int32 = 0
    var spin: Float = 0, epi: Float = 0
    var row0: Int32 = 0
}

/// The disc's gas dynamics (from the Rust renderer: render.rs step_gas, hydro.frag): Σ, Σ v_r, Σ r v_φ on a log-polar grid,
/// stepped on the GPU by the coordinate time that passes. Three textures, for the two Heun stages.
final class FlowGrid {
    static let W = 768, H = 320   // azimuth, radius
    static var seedNoise = 0.1     // the starting disc's random ripples in Σ
    static let reach = 60.0        // M: the furthest the grid goes (a bigger disc has the flow's structure inside that, fading out past it)
    let tex: [MTLTexture], spare: [MTLTexture]   // (spare: the outer rings' step, when the inner ones step more often)
    static var subcycle = !Env.isSet("BH_NOSUB")
    private(set) var split = (j: 0, k: 1)   // the inner rings, below j, step k times for each of the outer rings' steps
    private(set) var cur = 0, time = 0.0
    var dirty = true, debt = 12.0   // (12 M to stir up turbulence before the first picture)
    private var last: Double?
    /// The app's GPU time for the gas, ms a frame (nil: as many steps as it takes, for stills). Short of it, the gas runs slow, not the picture
    static var budgetMs: Double?
    private(set) var msPerStep = 0.5      // measured, a Heun step (both stages)
    private(set) var steps = 0, gpuMs = 0.0   // all of them, and their GPU time (for --flowbench)
    private(set) var lastMs = 0.0, lastSteps = 0   // the latest batch's GPU time and steps (the frame's budget counts it)
    let rates: MTLBuffer                  // flowRate's, each ring's fastest signal (1/M), for the next steps' length
    private var lastDt = 0.0

    /// Each ring's constants, for rows −2 … H + 1 (the step's tile reaches two beyond the grid): (r, v_K, v_K at the outer and inner
    /// faces), (ln(r/rmin), the stirring band's Ω, the band, Σ's equilibrium (r/r_isco)^−½), (the equilibrium orbit v_K √(1 − 3/2 h²), 0, 0, 0)
    private var table: MTLBuffer?, tableKey: [Float] = []

    private func rowTable(_ dev: MTLDevice, _ p: FlowParams) -> MTLBuffer {
        let key = [p.rmin, p.dl, p.rh, p.beta, p.isco, p.cs, p.spin, p.epi]
        if let table, key == tableKey { return table }

        let rmin = Double(p.rmin), dl = Double(p.dl), rh = Double(p.rh), beta = Double(p.beta), isco = Double(p.isco), hr = Double(p.cs)
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: rh, beta: beta, spin: Double(p.spin), epi: p.epi > 0.5) }
        var rows = [SIMD4<Float>]()

        for j in -2...(FlowGrid.H + 1) {
            let r = rmin * exp((Double(j) + 0.5) * dl), rp = r * exp(0.5 * dl), rm = r * exp(-0.5 * dl), vk = sqrt(r * grav(r))
            let lr = log(r / rmin), band = floor(lr / 0.14), rb = rmin * exp((band + 0.5) * 0.14)

            rows.append(SIMD4(Float(r), Float(vk), Float(sqrt(rp * grav(rp))), Float(sqrt(rm * grav(rm)))))
            rows.append(SIMD4(Float(lr), Float(sqrt(grav(rb) / rb)), Float(band), Float(pow(r / isco, -0.5))))
            rows.append(SIMD4(Float(vk * sqrt(1 - 1.5 * hr * hr)), 0, 0, 0))
        }

        let b = dev.makeBuffer(bytes: rows, length: rows.count * 16, options: .storageModeShared)!   // (a new one: frames in flight keep the old)

        table = b
        tableKey = key
        return b
    }

    init(_ dev: MTLDevice) {
        rates = dev.makeBuffer(length: FlowGrid.H * 4, options: .storageModeShared)!
        memset(rates.contents(), 0, FlowGrid.H * 4)

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: FlowGrid.W, height: FlowGrid.H, mipmapped: false)

        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        tex = (0..<3).map { _ in dev.makeTexture(descriptor: d)! }
        spare = (0..<2).map { _ in dev.makeTexture(descriptor: d)! }
    }

    /// Inner radius, logarithmic cell size and pseudo-Kerr exponent β = r_isco / r₊ − 1
    /// The fluid's gravity (as flowGrav in the shader)
    static func gravity(_ r: Double, rh: Double, beta: Double, spin a: Double, epi: Bool) -> Double {
        epi ? exp(6 / r - 16.0 / 3.0 * a * pow(r, -1.5) + 1.5 * a * a / (r * r)) / (r * r) : 1 / (pow(r, 2 - beta) * pow(max(r - rh, 1e-4), beta))
    }

    static func grid(_ d: Disc) -> (rmin: Double, dl: Double, beta: Double) {
        let rmin = settings.plunge ? d.RH + 0.45 * (d.RIN - d.RH) : 0.97 * d.RIN   // (without the plunge: gas leaves through the inner edge, as in α-disc simulations)
        return (rmin, log(min(settings.edge, FlowGrid.reach) / rmin) / Double(H), d.RIN / d.RH - 1)
    }

    func params(_ d: Disc) -> FlowParams {
        let g = FlowGrid.grid(d)
        var p = FlowParams()

        p.rmin = Float(g.rmin)
        p.dl = Float(g.dl)
        p.rh = Float(d.RH)
        p.beta = Float(g.beta)
        p.isco = Float(d.RIN)

        p.cs = Float(max(settings.height, 0.05))
        p.force = Float(0.6 * settings.stir)
        p.alpha = Float(settings.alpha)
        p.time = Float(time)
        p.field = Float(settings.magnet)
        p.eta = Float(settings.resist)
        p.fargo = settings.fargo ? 1 : 0
        p.solver = Float(settings.solver)
        p.spin = Float(settings.spin)
        p.epi = settings.epicycles ? 1 : 0
        return p
    }

    /// A Keplerian disc, Σ ∝ r^−½, seeded with small ripples (as render.rs)
    /// A Keplerian disc, Σ ∝ r^−½ (times `bump`, if set), seeded with small ripples (as render.rs). Its orbit is balanced against
    /// the pressure gradient, v_φ² = v_K² + (r/Σ) d(Σ c_s²)/dr, so it starts in equilibrium and only the ripples can grow.
    static var bump: (amp: Double, r0: Double, w: Double)?   // a Gaussian ring, ×(1 + (amp − 1) e^{−(r−r0)²/2w²}): the Rossby wave instability test (Li et al. 2000)
    func seed(_ d: Disc) {
        let g = FlowGrid.grid(d), W = FlowGrid.W, H = FlowGrid.H
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: d.RH, beta: g.beta, spin: settings.spin, epi: settings.epicycles) }

        func sig0(_ r: Double) -> Double {
            var x = pow(r / d.RIN, -0.5)
            if let b = FlowGrid.bump { x *= 1 + (b.amp - 1) * exp(-(r - b.r0) * (r - b.r0) / (2 * b.w * b.w)) }

            return x
        }

        let csr = max(settings.height, 0.05)

        func press(_ r: Double) -> Double {
            let c = csr * sqrt(r * grav(r))
            return sig0(r) * c * c
        }

        var data = [Float](repeating: 0, count: W * H * 4)
        var s: UInt32 = 0x2545_F491

        for j in 0..<H {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), h = 1e-3 * r
            let v2 = r * grav(r) + r / sig0(r) * (press(r + h) - press(r - h)) / (2 * h), vp = sqrt(max(v2, 0))

            for i in 0..<W {
                s ^= s << 13
                s ^= s >> 17
                s ^= s << 5

                let sigma = sig0(r) * (1 + FlowGrid.seedNoise * 2 * (Double(s) / Double(UInt32.max) - 0.5)), o = (j * W + i) * 4

                // (no field yet: the dynamo makes it)
                data[o] = Float(sigma)
                data[o + 2] = Float(sigma * r * vp)
                data[o + 3] = 0
            }
        }

        tex[cur].replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 16)
        time = 0
    }

    /// Advances the gas to the disc's clock `now` (M). Returns true if it moved.
    @discardableResult func step(_ cb: MTLCommandBuffer, to now: Double, _ d: Disc, _ pso: MTLComputePipelineState, shift: MTLComputePipelineState, noise: MTLTexture, rate: MTLComputePipelineState? = nil) -> Bool {
        if dirty {
            seed(d)
            dirty = false
            debt = max(debt, 12)
            last = nil
            lastDt = 0
            memset(rates.contents(), 0, FlowGrid.H * 4)
        }

        let elapsed = (last.map { min(max(now - $0, 0), 2) } ?? 0) + debt

        last = now
        debt = 0
        guard elapsed > 0, settings.flow > 0 else { return false }

        let g = FlowGrid.grid(d), cs = max(settings.height, 0.05)
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: d.RH, beta: g.beta, spin: settings.spin, epi: settings.epicycles) }

        // CFL limit at the inner edge, where the orbit is fastest and the cells smallest
        let bound = 0.35 * g.rmin * g.dl / (sqrt(g.rmin * grav(g.rmin)) * (1 + cs) + (settings.magnet != 0 ? 0.1 : 0))   // (0.1: the fastest Alfvén wave allowed)

        // … or, once there is one, from the flow's own fastest signal at the end of the last steps (growing by at most a quarter a time,
        // as that was a moment ago); the bound is for the worst case anywhere, and the fastest gas is rarely where the cells are smallest
        var dtMax = bound

        split = (0, 1)

        if rate != nil {
            let p = rates.contents().bindMemory(to: Float.self, capacity: FlowGrid.H)
            var m: Float = 0
            for j in 0..<FlowGrid.H { m = max(m, p[j]) }

            if m.isFinite && m > 0 {
                // The inner rings need far shorter steps than the outer (the orbit is faster and the cells smaller): split them off, to
                // step k times as often, where that costs least. Each side is stepped with a margin of rings past the split, wide
                // enough that what its edge gets wrong can't reach the rings it keeps (two rings a stage): no boundary between them is
                // ever frozen or guessed. (Not refluxed: the two sides' fluxes across the split differ a little, so mass isn't
                // conserved there exactly.)
                if FlowGrid.subcycle {
                    let H = FlowGrid.H
                    var tail = [Float](repeating: 0, count: H + 1)   // the fastest signal from ring j out
                    for j in stride(from: H - 1, through: 0, by: -1) { tail[j] = max(tail[j + 1], p[j]) }

                    var best = Double(H)

                    for k in [2, 4, 8, 16] {
                        // (the outer step reaches 4 rings in)
                        var j = 0
                        while j < H && tail[max(j - 4, 0)] > m / Float(k) { j += 1 }

                        j = max(((j + 7) / 8) * 8, 8)
                        let g = ((4 * k + 4 + 7) / 8) * 8
                        guard j + 8 < H else { continue }

                        let cost = (Double(min(j + g, H) * k) + Double(H - j + 8)) / Double(k)   // ring-steps per inner step's time

                        if cost < 0.85 * best {
                            best = cost
                            split = (j, k)
                        }
                    }
                }

                dtMax = min(0.4 * Double(split.k) / Double(m), lastDt > 0 ? 1.25 * lastDt : bound * Double(split.k))
            }
        }

        let most: Int

        if let b = FlowGrid.budgetMs { most = max(1, min(elapsed > 2 ? 400 : 40, Int(b * (elapsed > 2 ? 3 : 1) / max(msPerStep, 1e-3)))) }   // (a catch-up gets three times the budget)
        else { most = elapsed > 2 ? 4000 : 40 }

        let steps = min(max(Int((elapsed / dtMax).rounded(.up)), 1), most), dt = min(elapsed / Double(steps), dtMax)

        debt = min(max(elapsed - Double(steps) * dt, 0), debt)   // (what's left of a catch-up carries on next time; a slow frame just loses time)
        lastDt = dt

        var p = params(d)
        p.dt = Float(dt)
        let e = cb.makeComputeCommandEncoder()!

        e.setComputePipelineState(pso)
        e.setTexture(noise, index: 2)
        e.setBuffer(rowTable(cb.device, p), offset: 0, index: 1)

        let grid = MTLSize(width: FlowGrid.W, height: FlowGrid.H, depth: 1), tg = MTLSize(width: 16, height: 8, depth: 1)

        // one Heun step of dt over rings from..<to, from `src` (its result in the returned texture)
        func heun(_ src: MTLTexture, _ t1: MTLTexture, _ t2: MTLTexture, dt: Double, from: Int, to: Int, at t: Double) -> MTLTexture {
            var q = p

            q.dt = Float(dt)
            q.time = Float(t)
            q.row0 = Int32(from)

            let g = MTLSize(width: FlowGrid.W, height: to - from, depth: 1)

            // U* = U + dt L(U)
            q.stage = 0
            e.setBytes(&q, length: MemoryLayout<FlowParams>.stride, index: 0)
            e.setTexture(src, index: 0)
            e.setTexture(src, index: 1)
            e.setTexture(t1, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)

            // U' = ½ U + ½ (U* + dt L(U*))
            q.stage = 1
            e.setBytes(&q, length: MemoryLayout<FlowParams>.stride, index: 0)
            e.setTexture(t1, index: 0)
            e.setTexture(src, index: 1)
            e.setTexture(t2, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            guard settings.fargo else { return t2 }

            // then the orbit, as a shift
            e.setComputePipelineState(shift)
            e.setTexture(t2, index: 0)
            e.setTexture(t1, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            e.setComputePipelineState(pso)
            return t1
        }

        _ = grid
        let (J, K) = split, G = ((4 * K + 4 + 7) / 8) * 8

        for _ in 0..<steps {
            if K == 1 {
                let (a, b, c) = (cur, (cur + 1) % 3, (cur + 2) % 3)
                cur = heun(tex[a], tex[b], tex[c], dt: dt, from: 0, to: FlowGrid.H, at: time) === tex[b] ? b : c
            } else {
                let outer = heun(tex[cur], spare[0], spare[1], dt: dt, from: J - 8, to: FlowGrid.H, at: time)

                for i in 0..<K {
                    let (a, b, c) = (cur, (cur + 1) % 3, (cur + 2) % 3)
                    cur = heun(tex[a], tex[b], tex[c], dt: dt / Double(K), from: 0, to: min(J + G, FlowGrid.H), at: time + dt * Double(i) / Double(K)) === tex[b] ? b : c
                }

                // the outer rings into place (a shift by nothing: a copy)
                var q = p

                q.dt = 0
                q.row0 = Int32(J)

                e.setComputePipelineState(shift)
                e.setBytes(&q, length: MemoryLayout<FlowParams>.stride, index: 0)
                e.setTexture(outer, index: 0)
                e.setTexture(tex[cur], index: 3)
                e.dispatchThreads(MTLSize(width: FlowGrid.W, height: FlowGrid.H - J, depth: 1), threadsPerThreadgroup: tg)
                e.setComputePipelineState(pso)
            }

            time += dt
        }

        if let rate {   // the fastest signal now, for next time
            e.setComputePipelineState(rate)
            e.setBytes(&p, length: MemoryLayout<FlowParams>.stride, index: 0)
            e.setTexture(tex[cur], index: 0)
            e.setBuffer(rates, offset: 0, index: 1)
            e.dispatchThreads(MTLSize(width: FlowGrid.H, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        }

        e.endEncoding()
        cb.addCompletedHandler { [weak self] c in   // (the gas has its own command buffer, so this is its time alone)
            guard let self, c.gpuEndTime > c.gpuStartTime else { return }
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000 / Double(steps)

            self.gpuMs += ms * Double(steps)
            self.steps += steps
            self.lastMs = ms * Double(steps)
            self.lastSteps = steps
            self.msPerStep = 0.8 * self.msPerStep + 0.2 * ms
        }

        return true
    }

    var now: MTLTexture { tex[cur] }
}
