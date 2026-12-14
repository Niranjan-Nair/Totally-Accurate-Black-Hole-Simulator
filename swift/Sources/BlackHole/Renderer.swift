import Metal
import MetalKit
import simd
import KerrPhysics

/// The fluid grid's step and geometry, as the shader's Flow
struct FlowParams { var dt: Float = 0, time: Float = 0, rmin: Float = 0, dl: Float = 0, rh: Float = 0, beta: Float = 0, isco: Float = 0, cs: Float = 0, force: Float = 0, alpha: Float = 0, field: Float = 0, eta: Float = 0, fargo: Float = 0, solver: Float = 0; var stage: Int32 = 0; var spin: Float = 0, epi: Float = 0; var row0: Int32 = 0 }

/// The disc's gas dynamics (from the Rust renderer: render.rs step_gas, hydro.frag): Σ, Σ v_r, Σ r v_φ on a log-polar grid,
/// stepped on the GPU by the coordinate time that passes. Three textures, for the two Heun stages.
final class FlowGrid {
    static let W = 768, H = 320   // azimuth, radius
    static var seedNoise = 0.1     // the starting disc's random ripples in Σ
    static let reach = 60.0        // M: the furthest the grid goes (a bigger disc has the flow's structure inside that, fading out past it)
    let tex: [MTLTexture], spare: [MTLTexture]   // (spare: the outer rings' step, when the inner ones step more often)
    static var subcycle = ProcessInfo.processInfo.environment["BH_NOSUB"] == nil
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
        table = b; tableKey = key
        return b
    }
    init(_ dev: MTLDevice) {
        rates = dev.makeBuffer(length: FlowGrid.H * 4, options: .storageModeShared)!
        memset(rates.contents(), 0, FlowGrid.H * 4)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: FlowGrid.W, height: FlowGrid.H, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
        tex = (0..<3).map { _ in dev.makeTexture(descriptor: d)! }
        spare = (0..<2).map { _ in dev.makeTexture(descriptor: d)! }
    }
    /// Inner radius, logarithmic cell size and pseudo-Kerr exponent β = r_isco / r₊ − 1
    /// The fluid's gravity (as flowGrav in the shader)
    static func gravity(_ r: Double, rh: Double, beta: Double, spin a: Double, epi: Bool) -> Double {
        epi ? exp(6 / r - 16.0 / 3.0 * a * pow(r, -1.5) + 1.5 * a * a / (r * r)) / (r * r) : 1 / (pow(r, 2 - beta) * pow(max(r - rh, 1e-4), beta))
    }
    static func grid(_ d: Disc) -> (rmin: Double, dl: Double, beta: Double) {
        let rmin = cfg.plunge ? d.RH + 0.45 * (d.RIN - d.RH) : 0.97 * d.RIN   // (without the plunge: gas leaves through the inner edge, as in α-disc simulations)
        return (rmin, log(min(cfg.edge, FlowGrid.reach) / rmin) / Double(H), d.RIN / d.RH - 1)
    }
    func params(_ d: Disc) -> FlowParams {
        let g = FlowGrid.grid(d)
        var p = FlowParams(); p.rmin = Float(g.rmin); p.dl = Float(g.dl); p.rh = Float(d.RH); p.beta = Float(g.beta); p.isco = Float(d.RIN)
        p.cs = Float(max(cfg.height, 0.05)); p.force = Float(0.6 * cfg.stir); p.alpha = Float(cfg.alpha); p.time = Float(time)
        p.field = Float(cfg.magnet); p.eta = Float(cfg.resist); p.fargo = cfg.fargo ? 1 : 0; p.solver = Float(cfg.solver)
        p.spin = Float(cfg.spin); p.epi = cfg.epicycles ? 1 : 0
        return p
    }
    /// A Keplerian disc, Σ ∝ r^−½, seeded with small ripples (as render.rs)
    /// A Keplerian disc, Σ ∝ r^−½ (times `bump`, if set), seeded with small ripples (as render.rs). Its orbit is balanced against
    /// the pressure gradient, v_φ² = v_K² + (r/Σ) d(Σ c_s²)/dr, so it starts in equilibrium and only the ripples can grow.
    static var bump: (amp: Double, r0: Double, w: Double)?   // a Gaussian ring, ×(1 + (amp − 1) e^{−(r−r0)²/2w²}): the Rossby wave instability test (Li et al. 2000)
    func seed(_ d: Disc) {
        let g = FlowGrid.grid(d), W = FlowGrid.W, H = FlowGrid.H
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: d.RH, beta: g.beta, spin: cfg.spin, epi: cfg.epicycles) }
        func sig0(_ r: Double) -> Double {
            var x = pow(r / d.RIN, -0.5)
            if let b = FlowGrid.bump { x *= 1 + (b.amp - 1) * exp(-(r - b.r0) * (r - b.r0) / (2 * b.w * b.w)) }
            return x
        }
        let csr = max(cfg.height, 0.05)
        func press(_ r: Double) -> Double { let c = csr * sqrt(r * grav(r)); return sig0(r) * c * c }
        var data = [Float](repeating: 0, count: W * H * 4); var s: UInt32 = 0x2545_F491
        for j in 0..<H {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), h = 1e-3 * r
            let v2 = r * grav(r) + r / sig0(r) * (press(r + h) - press(r - h)) / (2 * h), vp = sqrt(max(v2, 0))
            for i in 0..<W {
                s ^= s << 13; s ^= s >> 17; s ^= s << 5
                let sigma = sig0(r) * (1 + FlowGrid.seedNoise * 2 * (Double(s) / Double(UInt32.max) - 0.5)), o = (j * W + i) * 4
                data[o] = Float(sigma); data[o + 2] = Float(sigma * r * vp); data[o + 3] = 0   // (no field yet: the dynamo makes it)
            }
        }
        tex[cur].replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 16)
        time = 0
    }
    /// Advances the gas to the disc's clock `now` (M). Returns true if it moved.
    @discardableResult func step(_ cb: MTLCommandBuffer, to now: Double, _ d: Disc, _ pso: MTLComputePipelineState, shift: MTLComputePipelineState, noise: MTLTexture, rate: MTLComputePipelineState? = nil) -> Bool {
        if dirty { seed(d); dirty = false; debt = max(debt, 12); last = nil; lastDt = 0; memset(rates.contents(), 0, FlowGrid.H * 4) }
        let elapsed = (last.map { min(max(now - $0, 0), 2) } ?? 0) + debt
        last = now; debt = 0
        guard elapsed > 0, cfg.flow > 0 else { return false }
        let g = FlowGrid.grid(d), cs = max(cfg.height, 0.05)
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: d.RH, beta: g.beta, spin: cfg.spin, epi: cfg.epicycles) }
        // CFL limit at the inner edge, where the orbit is fastest and the cells smallest
        let bound = 0.35 * g.rmin * g.dl / (sqrt(g.rmin * grav(g.rmin)) * (1 + cs) + (cfg.magnet != 0 ? 0.1 : 0))   // (0.1: the fastest Alfvén wave allowed)
        // … or, once there is one, from the flow's own fastest signal at the end of the last steps (growing by at most a quarter a time,
        // as that was a moment ago); the bound is for the worst case anywhere, and the fastest gas is rarely where the cells are smallest
        var dtMax = bound
        split = (0, 1)
        if rate != nil {
            let p = rates.contents().bindMemory(to: Float.self, capacity: FlowGrid.H)
            var m: Float = 0; for j in 0..<FlowGrid.H { m = max(m, p[j]) }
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
                        var j = 0; while j < H && tail[max(j - 4, 0)] > m / Float(k) { j += 1 }   // (the outer step reaches 4 rings in)
                        j = max(((j + 7) / 8) * 8, 8); let g = ((4 * k + 4 + 7) / 8) * 8
                        guard j + 8 < H else { continue }
                        let cost = (Double(min(j + g, H) * k) + Double(H - j + 8)) / Double(k)   // ring-steps per inner step's time
                        if cost < 0.85 * best { best = cost; split = (j, k) }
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
        var p = params(d); p.dt = Float(dt)
        let e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(pso); e.setTexture(noise, index: 2); e.setBuffer(rowTable(cb.device, p), offset: 0, index: 1)
        let grid = MTLSize(width: FlowGrid.W, height: FlowGrid.H, depth: 1), tg = MTLSize(width: 16, height: 8, depth: 1)
        // one Heun step of dt over rings from..<to, from `src` (its result in the returned texture)
        func heun(_ src: MTLTexture, _ t1: MTLTexture, _ t2: MTLTexture, dt: Double, from: Int, to: Int, at t: Double) -> MTLTexture {
            var q = p; q.dt = Float(dt); q.time = Float(t); q.row0 = Int32(from)
            let g = MTLSize(width: FlowGrid.W, height: to - from, depth: 1)
            q.stage = 0; e.setBytes(&q, length: MemoryLayout<FlowParams>.stride, index: 0)   // U* = U + dt L(U)
            e.setTexture(src, index: 0); e.setTexture(src, index: 1); e.setTexture(t1, index: 3); e.dispatchThreads(g, threadsPerThreadgroup: tg)
            q.stage = 1; e.setBytes(&q, length: MemoryLayout<FlowParams>.stride, index: 0)   // U' = ½ U + ½ (U* + dt L(U*))
            e.setTexture(t1, index: 0); e.setTexture(src, index: 1); e.setTexture(t2, index: 3); e.dispatchThreads(g, threadsPerThreadgroup: tg)
            guard cfg.fargo else { return t2 }
            e.setComputePipelineState(shift); e.setTexture(t2, index: 0); e.setTexture(t1, index: 3); e.dispatchThreads(g, threadsPerThreadgroup: tg)   // then the orbit, as a shift
            e.setComputePipelineState(pso); return t1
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
                var q = p; q.dt = 0; q.row0 = Int32(J)   // the outer rings into place (a shift by nothing: a copy)
                e.setComputePipelineState(shift); e.setBytes(&q, length: MemoryLayout<FlowParams>.stride, index: 0)
                e.setTexture(outer, index: 0); e.setTexture(tex[cur], index: 3)
                e.dispatchThreads(MTLSize(width: FlowGrid.W, height: FlowGrid.H - J, depth: 1), threadsPerThreadgroup: tg)
                e.setComputePipelineState(pso)
            }
            time += dt
        }
        if let rate {   // the fastest signal now, for next time
            e.setComputePipelineState(rate); e.setBytes(&p, length: MemoryLayout<FlowParams>.stride, index: 0); e.setTexture(tex[cur], index: 0); e.setBuffer(rates, offset: 0, index: 1)
            e.dispatchThreads(MTLSize(width: FlowGrid.H, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        }
        e.endEncoding()
        cb.addCompletedHandler { [weak self] c in   // (the gas has its own command buffer, so this is its time alone)
            guard let self, c.gpuEndTime > c.gpuStartTime else { return }
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000 / Double(steps)
            self.gpuMs += ms * Double(steps); self.steps += steps; self.lastMs = ms * Double(steps); self.lastSteps = steps
            self.msPerStep = 0.8 * self.msPerStep + 0.2 * ms
        }
        return true
    }
    var now: MTLTexture { tex[cur] }
}

struct Uniforms {
    var C = SIMD4<Float>(), K = SIMD4<Float>(), U0 = SIMD4<Float>(), E0 = SIMD4<Float>(), E1 = SIMD4<Float>(), E2 = SIMD4<Float>()
    var view = SIMD4<Float>(), film = SIMD4<Float>(), size = SIMD4<UInt32>(), pace = SIMD4<UInt32>()
    var fine = (SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>())
    var gen = (SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>())   // 16 float4s
    var stale = SIMD4<Float>()
    var echo = (SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1))   // 64 moments
    var echoInfo = SIMD4<Float>()
    var jecho = (SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1))
}

/// What the rays met, for a picture of w × h pixels. Tracing fills it; shading turns it into an image as often as you like.
let EXTRA_PIECES = 14   // (the most points of pieces a pixel can have room for, on average: about 13 pieces, as ray paths mostly go on unbroken)
final class RayCache {
    private(set) var recs: MTLBuffer, capacity: Int
    let used: MTLBuffer
    /// where the rays that got away went: needed only to draw the sky, once, after they are traced (made again by the next trace)
    var dirs: MTLBuffer?
    private(set) var pool: MTLBuffer, room: UInt32
    var w = 0, h = 0
    private let dev: MTLDevice
    /// room: pieces to make room for at first (by default about one a pixel; a view that has been traced before knows better)
    init(_ dev: MTLDevice, pixels: Int, room: UInt32? = nil) {
        self.dev = dev; capacity = max(pixels, 1)
        recs = dev.makeBuffer(length: capacity * Renderer.recordSize, options: .storageModePrivate)!
        self.room = max(min(room ?? UInt32(capacity), UInt32(capacity * EXTRA_PIECES)), 1)
        pool = dev.makeBuffer(length: Int(self.room) * Renderer.pieceSize, options: .storageModePrivate)!
        used = dev.makeBuffer(length: 4, options: .storageModePrivate)!
    }
    /// Records for a picture of this many pixels: made again (nothing in them is kept) if there are too few, or far too many.
    /// Only before tracing into it: the records are all written again then.
    func fit(_ pixels: Int) {
        guard pixels > capacity || pixels < capacity / 2 else { return }
        capacity = max(pixels, 1)
        recs = dev.makeBuffer(length: capacity * Renderer.recordSize, options: .storageModePrivate)!
        dirs = nil
    }
    /// How many overflow pieces the last trace asked for, room or not. Read only once the GPU is done with it.
    /// Makes room for this many, if there isn't: what didn't fit was lit then and there, in a frozen and coarser way,
    /// and shows as a patch with straight edges. Lets go of most of it if far less is needed. True if the rays have to be traced again.
    @discardableResult func grow(_ want: UInt32) -> Bool {
        let most = UInt32(capacity * EXTRA_PIECES), least = UInt32(max(capacity / 2, 1))   // (at most 252 bytes a pixel)
        if want > room {
            guard room < most else { return false }   // (at the most already: tracing again would change nothing)
            room = UInt32(min(Double(want) * 1.25, Double(most)))
        } else if want < room / 4 && room > least {   // far more than needed (as after a fall through the disc): give it back
            room = max(UInt32(min(Double(want) * 1.25, Double(most))), least)
        } else { return false }
        pool = dev.makeBuffer(length: Int(room) * Renderer.pieceSize, options: .storageModePrivate)!
        return true
    }
}

final class Renderer {
    static var zone: Double { max(0.45, log(cfg.edge) / 6.66) }   // eight of these, in ln r, have to reach the outer edge
    let dev: MTLDevice, queue: MTLCommandQueue
    private(set) var disc = Disc()
    static let recordSize = 32, pieceSize = 18, gasMaps = [(512, 384, 32), (768, 512, 48), (1024, 768, 64), (1536, 1024, 64)], mapW = 48, mapH = 30
    private let lib: MTLLibrary, variance: [Double], presentPSO: MTLRenderPipelineState
    private var stage: [String: MTLComputePipelineState], constants: [String: Double]   // the stages, and the constants compiled into them
    private var radial, colour: MTLBuffer
    private let rings: MTLBuffer
    private let galaxy, stars, noise, swell, small, halo, bright, smear: MTLTexture   // galaxy, stars: the real sky
    private let fine: MTLTexture
    private let skyParams: MTLBuffer
    let starCount: Int
    private var gas, light: MTLTexture, far = false
    let flow: FlowGrid, flowNoise: MTLTexture, flowRows: MTLBuffer   // the gas dynamics, the noise that stirs it, each ring's mean
    lazy var blank2D: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 1, height: 1, mipmapped: false); d.storageMode = .private
        return dev.makeTexture(descriptor: d)!
    }()
    var deepOrBlank: MTLTexture { cfg.deep ? deepMap ?? blank2D : blank2D }
    lazy var blank4: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false); d.storageMode = .private
        return dev.makeTexture(descriptor: d)!
    }()
    var deepFieldOrBlank: MTLTexture { cfg.deep ? deepField ?? blank4 : blank4 }
    var deepField: MTLTexture?   // the 3-D gas's field, averaged through the height, over its ring's rms (r, φ, z): for the radio view
    var deep: MHDDisc?, deepMap: MTLTexture?   // the 3-D gas (Settings.deep) and its density map: n_r × 4 n_φ, density over its ring's mean
    // The eddy census (Diagnostics.swift), made about once a second off the main thread, and the largest eddies, to ring in the gas
    struct Marker { var rc: Float = 0, phic: Float = 0, dr: Float = 0, dphi: Float = 0, t: Float = 0, p0: Float = 0, p1: Float = 0, p2: Float = 0 }
    static let maxMarks = 24
    /// an eddy's ring, from its extent in the flow grid (cells iMin…iMax of W round, radii rMin…rMax)
    static func marker(rc: Double, iMin: Int, iMax: Int, rMin: Double, rMax: Double, W: Int, t: Double) -> Marker {
        let phic: Double = (Double(iMin + iMax) / 2 + 0.5) / Double(W) * 2 * Double.pi
        let dphi: Double = Double(iMax - iMin + 1) / Double(W) * 2 * Double.pi
        return Marker(rc: Float(rc), phic: Float(phic), dr: Float(rMax - rMin), dphi: Float(dphi), t: Float(t))
    }
    private(set) var eddies = 0, eddyTime = -1.0
    private var marks = [Marker](), counting = false, marksGen = 0
    /// … at once (for stills)
    func countEddiesNow() {
        let vs = FlowField(flow, disc).census(), t = flow.time, W = FlowGrid.W
        marks = vs.prefix(Renderer.maxMarks).map { Renderer.marker(rc: $0.rc, iMin: $0.iMin, iMax: $0.iMax, rMin: $0.rMin, rMax: $0.rMax, W: W, t: t) }
        eddies = vs.count; eddyTime = t; marksGen += 1
    }
    /// Counts the eddies in the flow as it is now, in the background; the count and the rings follow when it is done
    func countEddies() { if !counting && cfg.flow > 0 { counting = true; snapshotWanted = true } }
    private var snapshotWanted = false
    private lazy var snapshot = dev.makeBuffer(length: FlowGrid.W * FlowGrid.H * 16, options: .storageModeShared)!
    /// The census's copy of the flow, made by the GPU after this frame's steps; counted in the background once the frame is done
    private func takeSnapshot(_ cb: MTLCommandBuffer) {
        guard snapshotWanted else { return }
        snapshotWanted = false
        let W = FlowGrid.W, H = FlowGrid.H, buf = snapshot, d = disc, t = flow.time
        let b = cb.makeBlitCommandEncoder()!
        b.copy(from: flow.now, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: W, height: H, depth: 1),
               to: buf, destinationOffset: 0, destinationBytesPerRow: W * 16, destinationBytesPerImage: W * H * 16)
        b.endEncoding()
        cb.addCompletedHandler { [self] _ in
            let px = Array(UnsafeBufferPointer(start: buf.contents().assumingMemoryBound(to: Float.self), count: W * H * 4))
            DispatchQueue.global(qos: .utility).async { [self] in
                let vs = FlowField(px, d).census()
                let m = vs.prefix(Renderer.maxMarks).map { Renderer.marker(rc: $0.rc, iMin: $0.iMin, iMax: $0.iMax, rMin: $0.rMin, rMax: $0.rMax, W: W, t: t) }
                DispatchQueue.main.async { [self] in eddies = vs.count; eddyTime = t; marks = Array(m); marksGen += 1; counting = false }
            }
        }
    }
    private var markMap: MTLTexture?
    private var baked: ([UInt8], MTLComputePipelineState?) = ([], nil)   // what the gas map was last made from
    var bars = 0.0
    private var frame = 0, starlight: MTLBuffer
    private(set) var hdr: MTLTexture?
    private var image: MTLTexture?, fresh: MTLTexture?, back: MTLTexture?
    private var meter = 0.0

    init(shaderPath: String) throws {
        dev = MTLCreateSystemDefaultDevice()!
        queue = dev.makeCommandQueue()!
        let opt = MTLCompileOptions(); opt.mathMode = .fast
        // The two noise fields come out the same every time (fixed seeds): made once, then read from the caches folder
        let clouds: (bytes: [Int8], variance: [Double])
        if let c = Renderer.readCache("clouds-v1", Clouds.N * Clouds.N * Clouds.N) { clouds = (c.bytes.withUnsafeBytes { Array($0.bindMemory(to: Int8.self)) }, c.variance) }
        else { clouds = Clouds.make(); Renderer.writeCache("clouds-v1", clouds.variance, clouds.bytes.withUnsafeBytes { Data($0) }) }
        let bc = Renderer.compressFine && dev.supportsBCTextureCompression
        let fineLevels = (0..<8).reduce(0) { n, l in n + ((FineField.NX >> l) + 3) / 4 * (((FineField.NY >> l) + 3) / 4) * max(FineField.NZ >> l, 1) * 8 }
        let fineCached = bc ? Renderer.readCache("fine-bc4-v1", fineLevels) : nil
        let fineBytes = dev.makeBuffer(length: fineCached == nil ? FineField.NX * FineField.NY * FineField.NZ : 1, options: .storageModeShared)!
        let fineVar = fineCached?.variance ?? FineField.make(into: fineBytes.contents().assumingMemoryBound(to: Int8.self))
        let src = try String(contentsOfFile: shaderPath, encoding: .utf8)
        variance = clouds.variance
        constants = Renderer.constants(disc)
        let head = constants.keys.sorted().enumerated().map { "constant float \($1) [[function_constant(\($0))]];\n" }.joined()
            + "#define NTAB \(Disc.N)\nconstant float VARS[8] = { \(variance.map { "\($0)" }.joined(separator: ", ")) };\n"
            + "constant float FVARS[8] = { \(fineVar.map { "\($0 / fineVar[0])" }.joined(separator: ", ")) };\n"
        let t0 = Date()
        lib = try dev.makeLibrary(source: head + src, options: opt)
        let t1 = Date()
        stage = try Renderer.specialise(lib, constants)
        if Renderer.verbose { print(String(format: "shaders: library %.0f ms, kernels %.0f ms", t1.timeIntervalSince(t0) * 1000, Date().timeIntervalSince(t1) * 1000)) }
        let all = MTLFunctionConstantValues()
        for (n, x) in constants { var f = Float(x); all.setConstantValue(&f, type: .float, withName: n) }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = try lib.makeFunction(name: "fullscreen", constantValues: all); d.fragmentFunction = try lib.makeFunction(name: "present", constantValues: all)
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        presentPSO = try dev.makeRenderPipelineState(descriptor: d)

        let rt = disc.radialTable, ct = disc.colourTable(tint: cfg.tint), st = disc.colourTable(tint: 0)
        starlight = dev.makeBuffer(bytes: st, length: st.count * 16)!
        radial = dev.makeBuffer(bytes: rt, length: rt.count * 4)!
        rings = dev.makeBuffer(length: Renderer.gasMaps.last!.0 * 176, options: .storageModePrivate)!   // (a Ring each)
        colour = dev.makeBuffer(bytes: ct, length: ct.count * 16)!
        let hd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Renderer.mapW, height: Renderer.mapH, mipmapped: false)
        hd.usage = [.shaderRead, .shaderWrite]; hd.storageMode = .private
        halo = dev.makeTexture(descriptor: hd)!; small = dev.makeTexture(descriptor: hd)!
        (hd.width, hd.height) = (64, 72)
        bright = dev.makeTexture(descriptor: hd)!; smear = dev.makeTexture(descriptor: hd)!
        let nd = MTLTextureDescriptor(), n = Clouds.N
        nd.textureType = .type3D; nd.pixelFormat = .r8Snorm; (nd.width, nd.height, nd.depth) = (n, n, n); nd.mipmapLevelCount = 8
        nd.storageMode = .shared; nd.usage = .shaderRead
        noise = dev.makeTexture(descriptor: nd)!
        let fd = MTLTextureDescriptor(); fd.textureType = .type3D; fd.pixelFormat = .r8Snorm
        (fd.width, fd.height, fd.depth) = (FineField.NX, FineField.NY, FineField.NZ); fd.mipmapLevelCount = 8; fd.storageMode = .private; fd.usage = .shaderRead
        if let c = fineCached { fine = Renderer.uploadBC4(dev, queue, c.bytes) } else {
        let fine8 = dev.makeTexture(descriptor: fd)!   // (private: laid out in tiles, so that nearby texels in 3D are near in memory)
        do {
            let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
            b.copy(from: fineBytes, sourceOffset: 0, sourceBytesPerRow: FineField.NX, sourceBytesPerImage: FineField.NX * FineField.NY,
                   sourceSize: MTLSizeMake(FineField.NX, FineField.NY, FineField.NZ), to: fine8, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOriginMake(0, 0, 0))
            b.generateMipmaps(for: fine8); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        if bc { let (t, data) = Renderer.bc4(dev, queue, fine8); fine = t; Renderer.writeCache("fine-bc4-v1", fineVar, data) } else { fine = fine8 }
        }
        noise.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: clouds.bytes, bytesPerRow: n, bytesPerImage: n * n)

        flow = FlowGrid(dev); flowRows = dev.makeBuffer(length: FlowGrid.H * 20, options: .storageModeShared)!   // (each ring's mean Σ, |B| and inflow, read back for the corona; and its mean v_r, v_φ)
        let nd2 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: 512, height: 512, mipmapped: true)
        nd2.usage = .shaderRead; nd2.storageMode = .shared
        flowNoise = dev.makeTexture(descriptor: nd2)!
        flowNoise.replace(region: MTLRegionMake2D(0, 0, 512, 512), mipmapLevel: 0, withBytes: Noise.fbmTexture(size: 512), bytesPerRow: 1024)
        // (the swelling and the ragged rim; and the 2-D flow's motions, as fine as its grid: see bakeSwell)
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 384, height: 768, mipmapped: false)
        wd.storageMode = .private; wd.usage = [.shaderRead, .shaderWrite]
        swell = dev.makeTexture(descriptor: wd)!
        gas = Renderer.gasTexture(dev, Renderer.gasMaps[1]); light = gas

        // the real sky: the Milky Way panorama, and the star catalogue binned on the faces of a cube
        galaxy = try MTKTextureLoader(device: dev).newTexture(URL: resource("milkyway", "jpg"),
                    options: [.SRGB: true, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue, .textureUsage: MTLTextureUsage.shaderRead.rawValue])
        let grid = try Stars.build(url: resource("stars", "bin"), perLuminance: false)   // (ln flux: the shader multiplies by Y(gT)/Y(T))
        starCount = grid.count
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: grid.width, height: grid.height, mipmapped: false)
        td.usage = .shaderRead; td.storageMode = .shared
        stars = dev.makeTexture(descriptor: td)!
        stars.replace(region: MTLRegionMake2D(0, 0, grid.width, grid.height), mipmapLevel: 0, withBytes: grid.texels, bytesPerRow: grid.width * 16)
        let ctab = Spectrum.colourTemperatureTable(), rot = Renderer.skyRotation()
        var sp = [Float](repeating: 0, count: 80)
        for i in 0..<3 { for j in 0..<3 { sp[i * 4 + j] = Float(rot[i][j]) } }
        for i in 0..<64 { sp[12 + i] = Float(ctab.lnT[i]) }
        sp[76] = Float(ctab.x0); sp[77] = Float(ctab.x1); sp[78] = 1.6e-7; sp[79] = 0.075   // gains as the Rust renderer's
        skyParams = dev.makeBuffer(bytes: sp, length: sp.count * 4)!
        let cb = queue.makeCommandBuffer()!
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: noise); b.generateMipmaps(for: flowNoise); b.endEncoding()
        cb.commit()
    }

    /// Simulation axes to equatorial (ICRS) ones, as rows: the galactic centre a little to the side of the hole in the opening view, the
    /// Milky Way across the frame on a diagonal (render.rs sky_rotation)
    static func skyRotation() -> [[Double]] {
        func dir(_ ra: Double, _ dec: Double) -> D3 { let (r, d) = (ra * .pi / 180, dec * .pi / 180); return D3(cos(d) * cos(r), cos(d) * sin(r), sin(d)) }
        let c1 = dir(266.405, -28.936), c2 = dir(192.859, 27.128), c3 = cross(c1, c2)   // galactic centre, north galactic pole
        let b1 = normalize(D3(0.42, 1.0, -0.10)), hint = D3(-0.45, 0, 0.9), b2 = normalize(hint - dot(hint, b1) * b1), b3 = cross(b1, b2)
        let b = [b1, b2, b3], c = [c1, c2, c3]
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { let x: Double = c[k][i] * b[k][j]; m[i][j] += x } } }
        return m
    }
    private static let kernels = ["stepFlow", "stepFlowT", "shiftFlow", "flowRate", "flowMeans", "bakeRings", "bakeMarks", "bakeGas", "bakeGasCol", "bakeLight", "bakeSwell", "traceRays", "traceHot", "shade", "resolve", "backdrop", "haloMap", "reduce", "streakIn", "streak", "tone"]
    private static let appleKernels = ["appleLight", "appleTiles", "apples"]   // (compiled when the first apple is let go)
    /// The stages with these constants compiled in. Takes a fifth of a second, and works on any thread.
    private static func specialise(_ lib: MTLLibrary, _ c: [String: Double], _ kernels: [String] = Renderer.kernels) throws -> [String: MTLComputePipelineState] {
        let v = MTLFunctionConstantValues()
        for (n, x) in c { var f = Float(x); v.setConstantValue(&f, type: .float, withName: n) }
        var out: [String: MTLComputePipelineState] = [:], failed: Error?; let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: kernels.count) { i in
            do { let p = try lib.device.makeComputePipelineState(function: lib.makeFunction(name: kernels[i], constantValues: v)); lock.withLock { out[kernels[i]] = p } }
            catch { lock.withLock { failed = error } }
        }
        if let e = failed { throw e }
        if ProcessInfo.processInfo.environment["BH_PSO"] != nil { for (k, p) in out.sorted(by: { $0.key < $1.key }) { print(k, p.maxTotalThreadsPerThreadgroup, p.threadExecutionWidth, p.staticThreadgroupMemoryLength) } }
        return out
    }

    static var tiled = true
    static var staleSign = Double(ProcessInfo.processInfo.environment["BH_STALESIGN"] ?? "-1") ?? 1
    static var reuse = !CommandLine.arguments.contains("--noreuse")
    private var reused = false, bakedShape: [UInt8] = []
    private(set) var mapTime: Float = 0
    static var columns = !CommandLine.arguments.contains("--nocolumns")   // bakeGasCol: a thread a column of the gas map
    static let verbose = ProcessInfo.processInfo.environment["BH_STATS"] != nil
    static let fpsLog = ProcessInfo.processInfo.environment["BH_FPSLOG"] != nil
    /// Keep the fine turbulence's field block-compressed (BC4: 4 bits a texel, half of r8). Reading it was most of the shading's time,
    /// and that time is in fetching it from memory: half the bytes, half the misses. The field is noise, and BC4's eight levels per
    /// 4 × 4 block leave an error of ~1/30 of its range, below what a sample of it adds to a pixel.
    static var compressFine = !CommandLine.arguments.contains("--nobc4")
    /// The same texture, every mip level of it compressed to BC4 (signed) on the CPU
    static func bc4(_ dev: MTLDevice, _ queue: MTLCommandQueue, _ src: MTLTexture) -> (MTLTexture, Data) {
        var all = Data()
        for level in 0..<src.mipmapLevelCount {
            let w = max(src.width >> level, 1), h = max(src.height >> level, 1), z = max(src.depth >> level, 1)
            let raw = dev.makeBuffer(length: w * h * z, options: .storageModeShared)!
            do {
                let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
                b.copy(from: src, sourceSlice: 0, sourceLevel: level, sourceOrigin: MTLOriginMake(0, 0, 0), sourceSize: MTLSizeMake(w, h, z),
                       to: raw, destinationOffset: 0, destinationBytesPerRow: w, destinationBytesPerImage: w * h)
                b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            }
            let bw = (w + 3) / 4, bh = (h + 3) / 4, blocks = dev.makeBuffer(length: bw * bh * z * 8, options: .storageModeShared)!
            let px = raw.contents().assumingMemoryBound(to: Int8.self), bp = blocks.contents().assumingMemoryBound(to: UInt64.self)
            DispatchQueue.concurrentPerform(iterations: z) { k in
                var v = [Int8](repeating: 0, count: 16)
                for by in 0..<bh { for bx in 0..<bw {
                    var hi = Int8.min, lo = Int8.max
                    for t in 0..<16 { let x = min(bx * 4 + t % 4, w - 1), y = min(by * 4 + t / 4, h - 1), e = max(px[(k * h + y) * w + x], -127); v[t] = e; hi = max(hi, e); lo = min(lo, e) }
                    var word = UInt64(UInt8(bitPattern: hi)) | UInt64(UInt8(bitPattern: lo)) << 8
                    if hi > lo {   // red0 > red1: red0, red1 and six values between, as indices 0, 1, 2…7 (red0 to red1)
                        let span = Double(Int(hi) - Int(lo))
                        for t in 0..<16 {
                            let p = Int((Double(Int(v[t]) - Int(lo)) * 7 / span).rounded())   // 0 at red1, 7 at red0
                            let idx = p == 7 ? 0 : p == 0 ? 1 : 8 - p
                            word |= UInt64(idx) << UInt64(16 + 3 * t)
                        }
                    }
                    bp[(k * bh + by) * bw + bx] = word
                } }
            }
            all.append(Data(bytes: blocks.contents(), count: blocks.length))
        }
        return (uploadBC4(dev, queue, all), all)
    }
    /// The fine field's BC4 texture, from its levels' blocks one after another
    static func uploadBC4(_ dev: MTLDevice, _ queue: MTLCommandQueue, _ data: Data) -> MTLTexture {
        let d = MTLTextureDescriptor(); d.textureType = .type3D; d.pixelFormat = .bc4_rSnorm
        (d.width, d.height, d.depth) = (FineField.NX, FineField.NY, FineField.NZ); d.mipmapLevelCount = 8; d.storageMode = .private; d.usage = .shaderRead
        let out = dev.makeTexture(descriptor: d)!
        let buf = data.withUnsafeBytes { dev.makeBuffer(bytes: $0.baseAddress!, length: data.count, options: .storageModeShared)! }
        let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
        var off = 0
        for level in 0..<8 {
            let w = max(FineField.NX >> level, 1), h = max(FineField.NY >> level, 1), z = max(FineField.NZ >> level, 1), bw = (w + 3) / 4, bh = (h + 3) / 4
            b.copy(from: buf, sourceOffset: off, sourceBytesPerRow: bw * 8, sourceBytesPerImage: bw * bh * 8, sourceSize: MTLSizeMake(w, h, z),
                   to: out, destinationSlice: 0, destinationLevel: level, destinationOrigin: MTLOriginMake(0, 0, 0))
            off += bw * bh * z * 8
        }
        b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        return out
    }
    // A cache file: its variances (8 doubles), then its bytes. Read only if it is exactly the size expected.
    private static var cacheDir: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Black Hole") }
    static func readCache(_ name: String, _ count: Int) -> (variance: [Double], bytes: Data)? {
        guard let d = try? Data(contentsOf: cacheDir.appendingPathComponent(name + ".bin")), d.count == 64 + count else { return nil }
        let v = d.prefix(64).withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }
        return (v, d.subdata(in: 64..<d.count))
    }
    static func writeCache(_ name: String, _ variance: [Double], _ bytes: Data) {
        guard variance.count == 8 else { return }
        var d = variance.withUnsafeBytes { Data($0) }; d.append(bytes)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? d.write(to: cacheDir.appendingPathComponent(name + ".bin"), options: .atomic)
    }   // the step from a tile in threadgroup memory (stepFlowT)
    var flowPSO: MTLComputePipelineState { stage[Renderer.tiled ? "stepFlowT" : "stepFlow"]! }
    var shiftPSO: MTLComputePipelineState { stage["shiftFlow"]! }
    var ratePSO: MTLComputePipelineState { stage["flowRate"]! }
    private var wanted: (Settings, () -> Void)?, building = false
    /// Puts new settings into effect, at once if nothing needs compiling. If they change faster than that, only the latest count.
    func apply(_ s: Settings, done: @escaping () -> Void) { wanted = (s.sane, done); build() }
    private func build() {
        guard !building, let (s, done) = wanted else { return }
        wanted = nil
        let old = cfg; cfg = s
        let d = Disc(), c = Renderer.constants(d), rt = d.radialTable, ct = d.colourTable(tint: cfg.tint), sl = d.colourTable(tint: 0)
        func tables() {
            radial = dev.makeBuffer(bytes: rt, length: rt.count * 4)!; colour = dev.makeBuffer(bytes: ct, length: ct.count * 16)!; starlight = dev.makeBuffer(bytes: sl, length: sl.count * 16)!
            applesLit = false
        }
        if c == constants { tables(); done(); return }
        let fruit = stage["apples"] != nil
        cfg = old; building = true   // (the camera and the stages must agree about spacetime: the old one, until the new ones are ready)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let st = try? Renderer.specialise(lib, c, Renderer.kernels + (fruit ? Renderer.appleKernels : []))
            DispatchQueue.main.async { [self] in
                building = false
                if let st {
                    if old.spin != s.spin || old.charge != s.charge || old.edge != s.edge || old.height != s.height || old.plunge != s.plunge { flow.dirty = true }
                    stage = st; constants = c; disc = d; cfg = s
                    tables()
                    done()
                }
                build()
            }
        }
    }

    private static func gasTexture(_ dev: MTLDevice, _ size: (Int, Int, Int), mips: Int = 6, format: MTLPixelFormat = .rg16Float) -> MTLTexture {   // (rg: density, and where markers are)
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = format; (d.width, d.height, d.depth) = size; d.mipmapLevelCount = mips
        d.storageMode = .private; d.usage = [.shaderRead, .shaderWrite]
        return dev.makeTexture(descriptor: d)!
    }
    /// What the shader compiler gets to know, so it can fold it all.
    /// The directions the clumps are read along in their noise, which repeats once every unit each way: round the orbit (T: the whole
    /// turn, an integer step (N, m, n), so that the pattern meets up with itself), outwards (R) and up (V), all three at right angles.
    /// Read along x alone, the turn passed N copies of the same strip, and going outwards met the same noise again each unit: in a
    /// thin disc, where N is 41 and a unit ~10 H, a regular lattice of identical clumps. The turn goes up and out as well, by (m, n) / N
    /// a copy, steps well spread (the plastic number's R2 sequence), so the copies it meets differ; outwards goes along no lattice
    /// direction, and never meets its noise again. The field is the same every way, so turning how it is read leaves the clumps be.
    /// Returns T, R and V; the turn is as long as `length` (to within rounding), as the clumps' length along the orbit is set by it.
    static func winding(_ length: Double) -> [Double] {
        let target = (0.7548777, 0.5698403)
        var best = (N: 1, m: 0, n: 0), score = Double.infinity
        for N in 1...max(1, Int(length) + 1) {
            func near(_ f: Double) -> ClosedRange<Int> { N <= 12 ? 0...N : max(0, Int((f * Double(N)).rounded()) - 3)...min(N, Int((f * Double(N)).rounded()) + 3) }
            for m in near(target.0) { for n in near(target.1) {
                let L = (Double(N * N + m * m + n * n)).squareRoot()
                let s = abs(L / length - 1) + 0.05 * hypot(Double(m) / Double(N) - target.0, Double(n) / Double(N) - target.1)
                if s < score { score = s; best = (N, m, n) }
            } }
        }
        let t = D3(Double(best.N), Double(best.m), Double(best.n)), e = simd_normalize(t)
        let v = D3(0.3090170, 0.9510565, 0.4142136), r = simd_normalize(v - simd_dot(v, e) * e), up = simd_cross(e, r)
        return [t.x, t.y, t.z, r.x, r.y, r.z, up.x, up.y, up.z]
    }
    private static func constants(_ d: Disc) -> [String: Double] {
        // the jets' light (KerrPhysics Jet): only with a gas supply, whose Ṁ sets their power with the flux and the spin
        let P = cfg.supply > 0 && !cfg.hot ? Jet.power(supply: cfg.supply, a: cfg.spin, q: cfg.charge, flux: cfg.holeFlux) : 0
        // … and in the radio view, the same jets at NU (instead of the sheath the hot flow's own model gives it)
        let Pr = cfg.supply > 0 && cfg.hot ? Jet.power(supply: cfg.supply, a: cfg.spin, q: cfg.charge, flux: cfg.holeFlux) : 0
        let radio = Jet.radioScales(power: Pr, rH: d.RH, omegaF: Jet.fieldOmega(a: cfg.spin, q: cfg.charge), mSun: cfg.mass)
        let jet = P > 0 ? Jet.intensityScale(power: P, rH: d.RH, omegaF: Jet.fieldOmega(a: cfg.spin, q: cfg.charge), mSun: cfg.mass) * d.perInverseLambda : D3()
        var k: [String: Double] = ["A": cfg.spin, "Q2": cfg.charge * cfg.charge, "ROUT": cfg.edge, "TAU": cfg.depth, "HR": cfg.height, "STALESIGN": Renderer.staleSign, "HPROF": d.state?.thinDisc == true || (cfg.supply == 0 && cfg.profile) ? 1 : 0, "HJ": cfg.torque, "HFLOOR": 0.005, "HPEAK": d.state.map { Accretion.thickness($0, a: cfg.spin, q: cfg.charge, cap: 10) } ?? cfg.height, "SIGMA": cfg.contrast, "ZONE": zone,
            "BIG": 1.05 * (1 - cfg.grain), "SMALL": 1.05 * cfg.grain,
            "WISP": cfg.fray, "FLOW": cfg.flow, "SWELL": cfg.swell, "RIM": cfg.ragged, "GLARE": cfg.glare, "FLARE": cfg.flare, "CORONA": cfg.supply > 0 ? Accretion.coronaHeating(eddington: cfg.light) : 0.8 * cfg.shadows, "SKY": cfg.sky, "SLEAK": Cfg.SLEAK, "TAUP": Cfg.TAUP, "RESC": max(Cfg.RESC, 1.3 * cfg.edge + 20),
            "RH": d.RH, "RIN": d.RIN, "RTR": d.RTR, "MDOT": d.MDOT, "EI": d.EI, "LI": d.LI, "TPEAK": d.TPEAK, "BLO": Disc.BLO, "BHI": Disc.BHI, "NSTEP": Cfg.NSTEP, "STEPMAX": Cfg.STEPMAX,
            "HOT": cfg.hot ? 1 : 0, "SHEATHW": ProcessInfo.processInfo.environment["BH_SHEATHW"].flatMap(Double.init) ?? 5, "SIGCUT": ProcessInfo.processInfo.environment["BH_SIGCUT"].flatMap(Double.init) ?? 0, "SHEATHZ": ProcessInfo.processInfo.environment["BH_SHEATHZ"].flatMap(Double.init) ?? 0, "HOTSTEP": ProcessInfo.processInfo.environment["BH_HOTSTEP"].flatMap(Double.init) ?? 0.1, "HOTRMIN": ProcessInfo.processInfo.environment["BH_HOTRMIN"].flatMap(Double.init) ?? 0, "HOTRMAX": ProcessInfo.processInfo.environment["BH_HOTRMAX"].flatMap(Double.init) ?? 30, "NOHOT": ProcessInfo.processInfo.environment["BH_NOHOT"] == nil ? 0 : 1, "HOTCOUNT": ProcessInfo.processInfo.environment["BH_HOTCOUNT"] == nil ? 0 : 1, "FARADAY": ProcessInfo.processInfo.environment["BH_NOFARADAY"] == nil ? 1 : 0, "MAGNET": cfg.magnet > 0 ? 1 : 0, "MARKS": cfg.ringEddies ? 1 : 0, "DEEP": cfg.deep ? 1 : 0, "LINES": cfg.magnet > 0 && cfg.fieldLines ? 1 : 0, "NU": cfg.nu, "NE0": cfg.ne0, "HOTOUT": d.state.map { $0.hotFlow || !$0.thinDisc ? d.RTR : 0 } ?? 1e9, "HOTH": cfg.hotH, "BETA0": cfg.beta0, "RHIGH": cfg.rHigh, "RLOW": 1,
            "JET": cfg.supply > 0 ? 0 : cfg.jet * Synchrotron.bzPower(a: cfg.spin, q: cfg.charge), "RG": Synchrotron.rgSun * cfg.hotMass, "OMH": Kerr.horizonOmega(a: cfg.spin, q: cfg.charge),
            "JETON": jet.x > 0 ? 1 : 0, "RJET": Pr > 0 ? 1 : 0, "LNJ0": radio.lnJ, "LNB0": radio.lnB, "LNCJ": log(Jet.cj), "LNCA": log(Jet.ca), "JETX": jet.x, "JETY": jet.y, "JETZ": jet.z, "OMF": Jet.fieldOmega(a: cfg.spin, q: cfg.charge), "GMAX": Jet.gammaMax, "JZ0": Jet.zFrom, "JZ1": Jet.zTo,
            "SPOT": cfg.spot, "SPOTR": max(cfg.spotR, d.RIN), "POL": cfg.pol ? 1 : 0, "PITCH": cfg.pitch * .pi / 180, "VERT": cfg.vert, "HTURB": cfg.hotTurb, "TBREF": cfg.tbRef * 1e-9]
        // where the clumps' noise is read: once round the orbit, the big clumps cover 4.1341 / (h/r / 0.05) of the noise's periods, the
        // small eddies 9 (Renderer.winding)
        for (name, w) in [("B", Renderer.winding(4.1341 * 0.05 / cfg.height)), ("S", Renderer.winding(9 * 0.05 / cfg.height))] {
            for (i, x) in w.enumerated() { k[name + ["TX", "TY", "TZ", "RX", "RY", "RZ", "VX", "VY", "VZ"][i]] = x }
        }
        if ProcessInfo.processInfo.environment["BH_CONST"] != nil { print(k.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")) }   // (to see what the shader was told)
        return k
    }

    // ── per-frame state ──
    func expose(_ reading: Double, dt: Double) {   // auto-exposure, smoothed; held when there is no disc to see
        guard reading > 1e-6, reading.isFinite else { return }
        meter = meter > 0 ? exp(log(meter) + (log(reading) - log(meter)) * (1 - exp(-min(dt, 0.1) / 0.3))) : reading
    }

    // ── the corona's flicker: the gas the flow brings to the hole, as it varied ──
    private(set) var inflow: [(t: Double, mdot: Double)] = []
    /// Measures the flow's rings (each ring's mean Σ, |B| and inflow) into flowRows
    func measureFlow(_ cb: MTLCommandBuffer) {
        guard let e = cb.makeComputeCommandEncoder() else { return }
        var fp = flow.params(disc)
        e.setComputePipelineState(stage["flowMeans"]!); e.setTexture(flow.now, index: 0); e.setBuffer(flowRows, offset: 0, index: 0)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 1)
        e.dispatchThreads(MTLSize(width: FlowGrid.H, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        e.endEncoding()
    }
    /// Notes the inflow at the grid's inner edge (Ṁ there, from the last measurement), once the flow has moved on
    func noteInflow() {
        guard flow.time > (inflow.last?.t ?? -1) + 0.25 else { return }
        let p = flowRows.contents().bindMemory(to: Float.self, capacity: FlowGrid.H * 3), v = Double(p[2 * FlowGrid.H + 2])
        guard v.isFinite else { return }
        inflow.append((flow.time, v)); if inflow.count > 8192 { inflow.removeFirst(inflow.count - 8192) }
    }
    /// The inflow at `back` M before the flow's present, next to its mean over the last 600 M (1 without enough of it)
    var inflowMean: Double {
        guard inflow.count > 16, let now = inflow.last?.t else { return 0 }
        var sum = 0.0, n = 0
        for e in inflow.reversed() { if e.t <= now - 600 { break }; sum += e.mdot; n += 1 }
        return n > 0 ? sum / Double(n) : 0
    }
    func inflowAt(_ back: Double, mean: Double) -> Double {
        guard mean > 0, let now = inflow.last?.t else { return 1 }
        let t = now - back
        // (the last at or before t, by halving: the record is in time order, and this runs 512 times a frame)
        guard let first = inflow.first, first.t <= t else { return 1 }
        var lo = 0, hi = inflow.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if inflow[m].t <= t { lo = m } else { hi = m - 1 } }
        let k = lo
        let a = inflow[k], b = inflow[min(k + 1, inflow.count - 1)], f = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        return min(max((a.mdot + (b.mdot - a.mdot) * f) / mean, 0.1), 4)
    }

    func uniforms(_ c: Cam, time: Double, refWidth: Double) -> Uniforms {
        func f(_ v: D4) -> SIMD4<Float> { SIMD4<Float>(v) }
        var u = Uniforms()
        u.C = f(D4(c.C, 0)); u.K = f(D4(c.K, c.f)); u.U0 = f(-c.uo); u.E0 = f(c.dir(c.vF))
        let R = c.us * c.dir(c.vR), U = c.us * c.dir(c.vU), cr = cos(cfg.roll), sr = sin(cfg.roll)
        u.E1 = f(cr * R + sr * U); u.E2 = f(cr * U - sr * R)
        u.view = f(D4(c.us, sin(c.az), cos(c.az), c.az))
        func generations(_ life: Double, _ from: Double) -> [Float] {   // life and age at birth in radians of orbit
            var gen = [Float]()
            for j in 0..<8 { for k in 0..<2 {
                let om = kep(max(exp(Double(j) * Renderer.zone), disc.RIN)).x, t = time * om / life + 0.5 * Double(k) + 0.618 * Double(j), g = floor(t)
                func h(_ a: Double) -> Double { let x = sin(g * 12.9898 + Double(j * 2 + k) * 78.233 + a) * 43758.5453; return x - floor(x) }
                gen += [Float(h(0)), Float(h(4)), Float(sin(.pi * (t - g))), Float((from + life * (t - g)) / om)]
            } }
            return gen
        }
        // big clumps last 4.5 radians of orbit, long enough to be sheared to the measured shape on average; small eddies, a fraction of that
        withUnsafeMutableBytes(of: &u.gen) { d in generations(4.5, 0.3).withUnsafeBytes { d.copyMemory(from: $0) } }
        withUnsafeMutableBytes(of: &u.fine) { d in generations(1.3, 0.2).withUnsafeBytes { d.copyMemory(from: $0) } }
        u.film = SIMD4(Float(cfg.exposure * 1.4 / (meter > 0 ? meter : 1)), Float(refWidth), c.fall ? 1 : 0, Float(time))   // (w: the disc's clock, for its finest eddies)
        noteInflow()   // (what the last frame measured)
        let mean = inflowMean
        if mean > 0 {   // (lights the corona's echo on the disc, and the jets' knots)   // the corona's flicker, going back in time far enough to reach the far side of the disc
            // (each slot the mean over its width: a wide disc's table is coarser than the flicker, and point samples would alias it)
            let sp = max(2, 2.2 * cfg.edge / 63), jsp = 2000.0 / 63   // (the jets: as far back as the record goes)
            func table(_ sp: Double) -> [Float] {
                var v = [Float](repeating: 1, count: 64)
                for k in 0..<64 {
                    var sum = 0.0
                    for j in 0..<8 { let back: Double = (Double(k) + (Double(j) - 3.5) / 8) * sp; sum += inflowAt(back, mean: mean) }
                    v[k] = Float(sum / 8)
                }
                return v
            }
            let v = table(sp), w = table(jsp)
            u.echo = (SIMD16(v[0..<16]), SIMD16(v[16..<32]), SIMD16(v[32..<48]), SIMD16(v[48..<64]))
            u.jecho = (SIMD16(w[0..<16]), SIMD16(w[16..<32]), SIMD16(w[32..<48]), SIMD16(w[48..<64]))
            u.echoInfo = SIMD4(1, Float(sp), Float(jsp), 0)
        }
        return u
    }

    // ── the stages ──
    /// The disc's density at this moment. Goes before everything that looks at the gas.
    func bake(_ cb: MTLCommandBuffer, _ u: Uniforms) {
        let away = length(D4(u.C)) / cfg.edge   // (C's last component is 0)
        if away > 1.65 { far = true } else if away < 1.5 { far = false }   // from afar there is time for a finer map, and the whole disc is in view
        let size = Renderer.gasMaps[min(prefs.gas + (far ? 1 : 0), Renderer.gasMaps.count - 1)]
        let fmt: MTLPixelFormat = cfg.ringEddies || (cfg.fieldLines && cfg.magnet > 0) ? .rg16Float : .r16Float   // (the second channel only for markers: every ray reads this map)
        if gas.width != size.0 || gas.pixelFormat != fmt { gas = Renderer.gasTexture(dev, size, format: fmt) }
        var level: UInt32 = gas.width > 1024 ? 2 : gas.width > 512 ? 1 : 0   // the light needs no more detail than that
        let lw = gas.width >> level
        if light.width != lw { light = Renderer.gasTexture(dev, (lw, gas.height >> level, gas.depth >> level), mips: 1, format: .r16Float) }
        // nothing to do if the gas hasn't moved: the disc is frozen, and neither the map nor the settings have changed
        var u = u
        // the gas in a command buffer of its own (committed first, so it runs first): its GPU time is measured, for the budget
        let fcb = queue.makeCommandBuffer()!
        let moved = flow.step(fcb, to: Double(u.film.w), disc, flowPSO, shift: stage["shiftFlow"]!, noise: flowNoise, rate: stage["flowRate"]!)
        takeSnapshot(fcb)
        fcb.commit()
        var deepMoved = false
        if cfg.deep {
            // (the radio view's hot flow takes the thick ring, the thin disc the thin one: switching makes the other afresh)
            if deep == nil || !(deep!.t.isFinite) || deep!.thick != cfg.hot { deep = MHDDisc.forApp(dev: dev, thick: cfg.hot); deep?.loadState(); deepMap = nil }
            if let deep {
                if deepMap == nil {
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: deep.n.0, height: deep.n.1 * 4, mipmapped: false)
                    d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private; deepMap = dev.makeTexture(descriptor: d)
                    d.pixelFormat = .rgba16Float; d.width = 2 * deep.n.0; deepField = dev.makeTexture(descriptor: d)   // (lower half, upper half)
                }
                if deep.warm { deep.saveState() }   // (once, past the warm-up: the next start begins from here)
                deepMoved = deep.tick(budget: deep.warm ? 0.004 : 0.008, map: deepMap, fieldMap: deepField)   // (twice while the turbulence grows: ~25 s rather than ~50)
            }
        } else if deep != nil { deep = nil }
        var same: [UInt8] = moved || deepMoved ? [1] : []
        same += withUnsafeBytes(of: marksGen) { Array($0) }
        same += withUnsafeBytes(of: &u.gen) { g in withUnsafeBytes(of: &u.fine) { f in Array(g) + Array(f) } }
        same += withUnsafeBytes(of: (gas.width, gas.height, gas.depth)) { Array($0) }
        if same == baked.0 && baked.1 === stage["bakeGas"] { return }
        // A big map, made every other frame: the gas turns with its orbit between, which the rays allow for (u.stale); what else changes
        // in a frame, the clumps' slow growth and decay, is a fraction of a per cent of their lives
        var shape = withUnsafeBytes(of: marksGen) { Array($0) }
        shape += withUnsafeBytes(of: (gas.width, gas.height, gas.depth, cfg)) { Array($0) }
        if Renderer.reuse && gas.width >= 1024 && !reused && shape == bakedShape && abs(u.film.w - mapTime) < 2 { reused = true; return }
        reused = false; bakedShape = shape; mapTime = u.film.w
        baked = (same, stage["bakeGas"])
        let e = cb.makeComputeCommandEncoder()!
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); e.setTexture(noise, index: 0)
        var cells = SIMD3(UInt32(gas.width), UInt32(gas.height), UInt32(gas.depth))
        e.setComputePipelineState(stage["bakeRings"]!); e.setBuffer(rings, offset: 0, index: 1); e.setBytes(&cells, length: 16, index: 2)
        e.dispatchThreads(MTLSize(width: gas.width, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        var fp = flow.params(disc)
        e.setComputePipelineState(stage["flowMeans"]!); e.setTexture(flow.now, index: 0); e.setBuffer(flowRows, offset: 0, index: 0)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 1)
        e.dispatchThreads(MTLSize(width: FlowGrid.H, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        e.setBuffer(rings, offset: 0, index: 1)
        e.setTexture(noise, index: 0); e.setBuffer(flowRows, offset: 0, index: 4)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)   // (flowMeans had its rings there)
        e.setComputePipelineState(stage["bakeSwell"]!); e.setTexture(swell, index: 1); e.setTexture(flow.now, index: 3); e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 3)
        e.dispatchThreads(MTLSize(width: swell.width, height: swell.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))   // (after the rings' means: it reads them)
        e.setComputePipelineState(stage["bakeGas"]!); e.setTexture(swell, index: 2); e.setTexture(flow.now, index: 3); e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 3)
        e.setTexture(cfg.deep ? deepMap ?? swell : swell, index: 5)   // (unread without DEEP)
        e.setTexture(gas, index: 1)
        if gas.pixelFormat == .rg16Float {   // the markers, flat: made first, for bakeGas to copy into each height
            if markMap?.width != gas.width || markMap?.height != gas.height {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: gas.width, height: gas.height, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private; markMap = dev.makeTexture(descriptor: d)
            }
            var nm = Int32(cfg.ringEddies ? marks.count : 0)
            if marks.isEmpty { var none = Marker(); e.setBytes(&none, length: MemoryLayout<Marker>.stride, index: 5) } else { e.setBytes(marks, length: marks.count * MemoryLayout<Marker>.stride, index: 5) }
            e.setBytes(&nm, length: 4, index: 6); e.setTexture(markMap, index: 4)
            e.setComputePipelineState(stage["bakeMarks"]!)
            e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
            e.setComputePipelineState(stage["bakeGas"]!)
        } else { e.setTexture(markMap ?? gas, index: 4) }   // (unread)
        if Renderer.columns { e.setComputePipelineState(stage["bakeGasCol"]!); e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)) }
        else { e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: gas.depth), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4)) }
        e.endEncoding()
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: gas); b.endEncoding()
        let l = cb.makeComputeCommandEncoder()!
        l.setComputePipelineState(stage["bakeLight"]!); l.setBytes(&level, length: 4, index: 1); l.setTexture(gas, index: 0); l.setTexture(light, index: 1); l.setTexture(swell, index: 2)
        let n = light.depth / 2, rows = min(8, max(1, 64 / n))   // (a thread a height, a few rows of them a group: see bakeLight)
        l.dispatchThreadgroups(MTLSize(width: (light.height + rows - 1) / rows, height: 2, depth: 1), threadsPerThreadgroup: MTLSize(width: n, height: rows, depth: 1))
        l.endEncoding()
    }
    /// Returns where, once the GPU is done, the number of overflow pieces the rays so far asked for will be (room or not).
    @discardableResult func trace(_ cb: MTLCommandBuffer, _ u: Uniforms, into c: RayCache, rows: Range<Int>) -> MTLBuffer {
        var u = u; u.size = SIMD4(UInt32(c.w), UInt32(c.h), UInt32(rows.lowerBound), 0)
        if rows.lowerBound == 0 { let b = cb.makeBlitCommandEncoder()!; b.fill(buffer: c.used, range: 0..<4, value: 0); b.endEncoding() }
        var room = c.room
        let e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(stage[cfg.hot ? "traceHot" : "traceRays"]!)
        e.setTexture(deepOrBlank, index: 6); e.setTexture(deepFieldOrBlank, index: 7)   // (the 3-D gas's maps: read only with DEEP)
        e.setTexture(swell, index: 8)   // (the disc's own thickness: swellAt)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        if c.dirs == nil { c.dirs = dev.makeBuffer(length: c.capacity * 16, options: .storageModePrivate)! }
        e.setBuffer(c.recs, offset: 0, index: 1); e.setBuffer(c.dirs, offset: 0, index: 2)
        e.setBuffer(radial, offset: 0, index: 3); e.setBuffer(colour, offset: 0, index: 4)
        e.setBuffer(c.pool, offset: 0, index: 5); e.setBuffer(c.used, offset: 0, index: 6); e.setBytes(&room, length: 4, index: 7)
        e.setTexture(gas, index: 0); e.setTexture(noise, index: 1); e.setTexture(light, index: 2)
        var fp = flow.params(disc)
        e.setTexture(flow.now, index: 3); e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 8); e.setBuffer(flowRows, offset: 0, index: 9)
        e.dispatchThreads(MTLSize(width: c.w, height: rows.count, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.endEncoding()
        let wanted = dev.makeBuffer(length: 4, options: .storageModeShared)!
        let b = cb.makeBlitCommandEncoder()!; b.copy(from: c.used, sourceOffset: 0, to: wanted, destinationOffset: 0, size: 4); b.endEncoding()
        return wanted
    }

    /// Lights the records and puts the picture on screen. Returns where the exposure reading will be once the GPU is done.
    func shade(_ cb: MTLCommandBuffer, _ u: Uniforms, _ c: RayCache, canvas: (Int, Int), samples: Double, newSky: Bool, to pass: MTLRenderPassDescriptor) -> MTLBuffer {
        if image?.width != canvas.0 || image?.height != canvas.1 {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: canvas.0, height: canvas.1, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
            hdr = dev.makeTexture(descriptor: d); fresh = dev.makeTexture(descriptor: d); back = dev.makeTexture(descriptor: d)
            image = fresh   // (the finished picture goes where the gas's light was: that has been used up by then, and is made anew next frame)
        }
        var u = u; u.size = SIMD4(UInt32(c.w), UInt32(c.h), 0, 0); u.film.y = Float(c.w) / u.film.y
        u.pace = SIMD4(UInt32(samples * 16), 0, 0, 0)   // (in sixteenths)
        let sums = dev.makeBuffer(length: Renderer.mapW * Renderer.mapH * 8, options: .storageModeShared)!
        let e = cb.makeComputeCommandEncoder()!
        func run(_ p: MTLComputePipelineState, _ w: Int, _ h: Int, _ t: [MTLTexture?]) {
            e.setComputePipelineState(p)
            for (i, x) in t.enumerated() { e.setTexture(x, index: i) }
            e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setBuffer(c.recs, offset: 0, index: 1); e.setBuffer(c.dirs, offset: 0, index: 2)
        e.setBuffer(radial, offset: 0, index: 3); e.setBuffer(colour, offset: 0, index: 4)
        e.setBuffer(c.pool, offset: 0, index: 5); e.setTexture(deepOrBlank, index: 6); e.setTexture(swell, index: 8)
        run(stage["shade"]!, c.w, c.h, [gas, fresh, fine, light])
        if newSky {
            e.setBuffer(starlight, offset: 0, index: 4)
            e.setBuffer(skyParams, offset: 0, index: 6)
            run(stage["backdrop"]!, c.w, c.h, [galaxy, back, stars])
        }
        run(stage["resolve"]!, c.w, c.h, [fresh, back, hdr])
        if !apples.isEmpty && !cfg.hot { drawApples(e, u, c, run) }
        e.setBuffer(sums, offset: 0, index: 0); e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        run(stage["reduce"]!, Renderer.mapW, Renderer.mapH, [hdr, small])
        run(stage["haloMap"]!, Renderer.mapW, Renderer.mapH, [small, halo])
        if cfg.flare > 0 {
            run(stage["streakIn"]!, smear.width, smear.height, [hdr, bright])
            run(stage["streak"]!, smear.width, smear.height, [bright, smear])
        }
        run(stage["tone"]!, c.w, c.h, [hdr, halo, image, smear])
        e.endEncoding()
        let r = cb.makeRenderCommandEncoder(descriptor: pass)!
        var used = SIMD2<Float>(Float(c.w), Float(c.h))
        r.setRenderPipelineState(presentPSO); r.setFragmentTexture(image, index: 0); r.setFragmentBytes(&used, length: 8, index: 0)
        frame += 1
        var film = SIMD4(Float(cfg.grain35), Float(frame % 4096 * 3), Float(bars), Float(c.w) / Float(c.h))
        r.setFragmentBytes(&film, length: 16, index: 1)
        r.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        r.endEncoding()
        return sums
    }
    // ── the apples (Apple.swift) ──
    private(set) var apples: [Apple] = []
    var appleTime = 0.0                        // their clock, M
    private var applesLit = false              // whether the disc's light on them is up to date
    private var appleLit: MTLBuffer?, appleTiles: MTLBuffer?
    static let allTiles = CommandLine.arguments.contains("--alltiles")   // (look for them in every pixel: to check that the tiles miss none)
    /// Lets go of one from where the viewer is, once its stages are there (a moment, the first time). Not in the radio view, where it would show as nothing
    func drop(_ f: @escaping () -> Flight, wait: Bool = false) {
        guard !cfg.hot else { return }
        func go() {
            guard let a = Apple(f(), at: appleTime) else { return }
            if apples.count >= Apple.most { apples.removeFirst() }
            apples.append(a); applesLit = false
        }
        if stage["apples"] != nil { go(); return }
        guard !ripening else { return }
        ripening = true
        let l = lib, c = constants
        func make() -> [String: MTLComputePipelineState]? {
            do { return try Renderer.specialise(l, c, Renderer.appleKernels) } catch { fputs("No apple: \(error)\n", stderr); return nil }
        }
        func ready(_ st: [String: MTLComputePipelineState]?) {
            ripening = false
            guard let st else { return }
            if c == constants { stage.merge(st) { $1 }; go() } else { drop(f) }   // (the settings changed meanwhile: again, for the new ones)
        }
        if wait { ready(make()) } else { DispatchQueue.global(qos: .userInitiated).async { let st = make(); DispatchQueue.main.async { ready(st) } } }
    }
    private var ripening = false
    func clearApples() { apples = []; appleLit = nil; appleTiles = nil }
    private func drawApples(_ e: MTLComputeCommandEncoder, _ u: Uniforms, _ c: RayCache, _ run: (MTLComputePipelineState, Int, Int, [MTLTexture?]) -> Void) {
        let from = Double(length(SIMD3(u.C.x, u.C.y, u.C.z)))
        apples.removeAll { $0.gone(at: appleTime, from: from) }
        guard !apples.isEmpty else { clearApples(); return }
        guard stage["apples"] != nil else { return }
        let one = MemoryLayout<Apple.Entry>.stride
        if !applesLit || appleLit == nil {
            let m = apples.flatMap { $0.moments() }
            if appleLit == nil { appleLit = dev.makeBuffer(length: Apple.most * Apple.knots * 6 * 16, options: .storageModePrivate) }
            e.setBuffer(dev.makeBuffer(bytes: m, length: m.count * one, options: .storageModeShared), offset: 0, index: 0); e.setBuffer(appleLit, offset: 0, index: 1)
            e.setBuffer(colour, offset: 0, index: 4); e.setComputePipelineState(stage["appleLight"]!)
            e.dispatchThreads(MTLSize(width: m.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            applesLit = true
        }
        // the part of each fall whose light could be arriving now
        var table: [Apple.Entry] = [], info: [Apple.Info] = [], n = Int32(apples.count), u = u
        for a in apples {
            let back = min(max(appleTime - a.born, 1e-3), 2.5 * (from + a.top) + 150)
            table += a.table(now: appleTime, back: back, az: Double(u.view.w)); info.append(a.info(now: appleTime, back: back))
        }
        let tw = (c.w + 7) / 8, th = (c.h + 7) / 8
        if (appleTiles?.length ?? 0) < tw * th { appleTiles = dev.makeBuffer(length: tw * th, options: Renderer.allTiles ? .storageModeShared : .storageModePrivate) }
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); e.setBuffer(c.recs, offset: 0, index: 1)
        e.setBuffer(colour, offset: 0, index: 4); e.setBuffer(appleTiles, offset: 0, index: 7)
        e.setBytes(info, length: info.count * MemoryLayout<Apple.Info>.stride, index: 8)
        e.setBuffer(dev.makeBuffer(bytes: table, length: table.count * one, options: .storageModeShared), offset: 0, index: 9)
        e.setBuffer(appleLit, offset: 0, index: 10); e.setBytes(&n, length: 4, index: 11)
        if Renderer.allTiles { memset(appleTiles!.contents(), 1, tw * th) } else { run(stage["appleTiles"]!, tw, th, []) }
        run(stage["apples"]!, c.w, c.h, [gas, hdr, fine, light, back])
    }

    /// Lets go of the picture's textures and the gas map (made again, at the size wanted, by the next frame)
    func releaseCanvas() {
        image = nil; hdr = nil; fresh = nil; back = nil
        gas = Renderer.gasTexture(dev, (8, 8, 8), mips: 1); light = gas; baked = ([], nil)
    }
    /// brightness-weighted mean brightness of the gas, raised by how much of the frame it lights up
    // the radio view's 230 GHz flux, from the mean brightness temperature over the picture (reduce's sums, in the radio view T_b),
    // for the readout: meanTb (10⁹ K) and the picture's height over width
    var meanTb = 0.0, radioAspect = 1.0
    func noteRadio(_ b: MTLBuffer) {
        let n = Renderer.mapW * Renderer.mapH, p = b.contents().bindMemory(to: SIMD2<Float>.self, capacity: n)
        var s = 0.0; for i in 0..<n { s += Double(p[i].x) }
        if s.isFinite { meanTb = s / Double(n) }
        if let h = hdr { radioAspect = Double(h.height) / Double(h.width) }
    }
    func reading(_ b: MTLBuffer) -> Double {
        let n = Renderer.mapW * Renderer.mapH, p = b.contents().bindMemory(to: SIMD2<Float>.self, capacity: n)
        var s = D2(); for i in 0..<n { s += D2(p[i]) }
        s /= Double(n)
        return s.y > 1e-7 ? s.x / s.y + 4 * s.y : 0
    }
}

/// The interactive view. While the camera moves, rays are traced every frame at whatever resolution fits the time budget.
/// When it stops, a full-resolution set is traced a strip at a time and then only re-lit.
final class Viewport: NSObject, MTKViewDelegate {
    private var lastLog = 0.0
    let r: Renderer
    var flight = Flight(), input: () -> Input = { Input() }, onFrame: (Cam, Flight, String) -> Void = { _, _, _ in }
    var paused = false
    let wallpaper: Bool
    private var finished = 0                   // frames drawn at full sharpness
    var ready: Bool { finished > 40 }
    func refresh() { finished = 0 }
    private var budget: Double { prefs.budget / 1e3 }
    private var pixels: Double { prefs.pixels * 1e6 }
    private var lit = cfg, next: Flight?, hole = D2(cfg.spin, cfg.charge)   // what the rays were last traced for; a view to jump to
    var pace = 1.0                             // how fast the disc runs, next to its own speed
    private var live: RayCache?, full: RayCache?
    private var traces = 0                     // which set of full-resolution rays is being traced, so a late reading can't spoil a newer one
    private var last: Flight?, still = 0, rowsDone = 0, scale = 0.5, time = 0.0, clock = CACurrentMediaTime()
    private var counted = 0.0
    private var gpuDone = 0.0, liveSamples = 8.0
    private var density = 0.0, liveArea = 0   // pieces a pixel the last live rays needed (to size the next caches), and how many pixels they were
    private var gpuMs = 0.0, fps = 60.0, samples = 9.0, shown: RayCache?
    private let inFlight = DispatchSemaphore(value: 2)
    private static let maxScale = 0.8

    init(_ r: Renderer, wallpaper: Bool = false) {
        if Renderer.fpsLog { print("fpslog: on (a line every 2 s while the window draws)"); fflush(stdout) }
        self.r = r; self.wallpaper = wallpaper
    }
    func show(_ s: Settings, from f: Flight? = nil) {
        if let f { next = f }
        r.apply(s) { [weak self] in
            guard let v = self else { return }
            if let f = v.next { v.flight = f; v.next = nil }
            if v.hole != D2(cfg.spin, cfg.charge) {   // a different spacetime: a fall can't carry on in it, and the horizon may have come closer
                v.hole = D2(cfg.spin, cfg.charge); v.r.clearApples()
                if v.flight.mode != .free { v.flight = Flight() }
            }
            let l = length(v.flight.P), least = v.r.disc.RH + 0.6
            if v.flight.mode == .free && l < least { v.flight.P *= least / l }
            v.finished = 0
        }
    }
    func restart() { live = nil; full = nil; last = nil; finished = 0 }
    /// Lets go of an apple from where the camera is
    func dropApple() { r.drop { [unowned self] in flight } }
    /// The apples' clock: the disc's, as both are seen from afar (they freeze together, too); while the camera itself falls, the time its
    /// own fall takes, so that the two fall side by side as they should. Far out, where a fall takes hours of it, it runs as the slingshot's does
    private func ageApples(_ dt: Double, from chart: Double) {
        guard let a = r.apples.last else { return }
        if flight.mode == .falling { r.appleTime += max(flight.chart - chart, 0); return }
        guard !paused else { return }
        var rate = cfg.speed * pace
        if let x = a.radius(at: r.appleTime), rate > 0 { let k = min(max((x - 50) / 50, 0), 1); rate = max(rate, pow(x, 1.5) / (3 * 2.0.squareRoot()) * k * k * (3 - 2 * k)) }
        r.appleTime += min(dt, 0.1) * rate
    }
    /// Lets go of everything that only this view needs, so it holds no memory while it isn't drawing; the next frame makes it all again
    func release() { restart(); shown = nil; r.releaseCanvas() }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) { restart() }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = now - clock; clock = now
        let chart = flight.chart
        flight.step(dt, input(), r.disc)
        ageApples(dt, from: chart)
        let wide = cfg.wide || flight.sling ? 1.0 : 0.0
        r.bars += (wide - r.bars) * (1 - exp(-min(dt, 0.1) / 0.5)); if abs(wide - r.bars) < 0.002 { r.bars = wide }
        if !paused { time += min(dt, 0.1) * cfg.speed * pace }
        guard view.window?.occlusionState.contains(.visible) == true || (wallpaper && !ready) else { return }   // don't burn battery unseen
        let W = Int(view.drawableSize.width), H = Int(view.drawableSize.height)
        guard W > 16, H > 16 else { return }
        inFlight.wait()
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let cb = r.queue.makeCommandBuffer() else { inFlight.signal(); return }

        let cam = flight.camera()
        var u = r.uniforms(cam, time: time, refWidth: Double(view.bounds.width))
        let fit = min(1, sqrt(pixels / Double(W * H))), FW = Int(Double(W) * fit), FH = Int(Double(H) * fit)
        // the wallpaper's camera holds still, so its quick live picture is only seen for a moment before the full one replaces it:
        // it needn't be sharper than that, and once the full one is up it isn't needed at all
        let top = wallpaper ? min(Viewport.maxScale, fit) : Viewport.maxScale
        scale = min(scale, top)
        r.bake(cb, u); u.stale.x = u.film.w - r.mapTime
        if cfg.hot && !paused && cfg.speed > 0 { last = nil }
        if now - counted > 1 { counted = now; r.countEddies() }   // (the census, about once a second)   // (the hot flow is traced whole every frame: it turns, and its hotspot orbits)
        var traced = false, wanted: MTLBuffer?, fullDone = false
        var like = cfg; like.exposure = lit.exposure; like.glare = lit.glare; like.speed = lit.speed; like.flare = lit.flare; like.grain35 = lit.grain35; like.wide = lit.wide   // (these don't change what the rays meet)
        // Only one set of rays is kept at a time, as most of the memory is theirs: the live ones are let go once the full picture
        // is up, and the full ones as soon as the view changes (they no longer match it). Each is made with room for as many pieces
        // a pixel as the live rays last needed, so that it seldom has to be traced twice.
        func room(_ pixels: Int) -> UInt32? { density > 0 ? UInt32(density * Double(pixels) * 1.1) : nil }
        if live == nil && (flight != last || like != lit || rowsDone < FH) { last = nil }
        if flight != last || like != lit {
            last = flight; lit = like; still = 0; rowsDone = 0; traced = true
            if full != nil { if shown === full { shown = nil }; full = nil }
            let w = Int(Double(W) * scale), h = Int(Double(H) * scale)
            if live == nil { live = RayCache(r.dev, pixels: w * h, room: room(w * h)) }
            let live = live!
            live.w = w; live.h = h; live.fit(w * h)
            wanted = r.trace(cb, u, into: live, rows: 0..<live.h)
            traces += 1
        } else {
            still += 1
            if still > 5 && rowsDone < FH {
                if full == nil { full = RayCache(r.dev, pixels: FW * FH, room: room(FW * FH)) }
                full!.w = FW; full!.h = FH
                let n = min(FH - rowsDone, max(8, max(liveArea, 1) / FW / 2))
                let w = r.trace(cb, u, into: full!, rows: rowsDone..<rowsDone + n)
                rowsDone += n
                if rowsDone >= FH { wanted = w; fullDone = true }
            }
        }
        guard let src = rowsDone >= FH ? full : live else { inFlight.signal(); return }
        let gen = traces, cache = fullDone ? full : live
        // a still picture gets as many samples as there is time for
        let n = traced ? liveSamples : samples, newSky = traced || shown !== src, settled = !traced && !newSky && src === full
        shown = src
        if settled { finished += 1 }
        if settled && finished == 1 { self.live = nil }   // (made again if the view changes)
        // the picture's textures need only be as big as the picture can get: no bigger than the window, nor than the most traced
        let canvas = (min(W, max(FW, Int(Double(W) * top) + 1)), min(H, max(FH, Int(Double(H) * top) + 1)))
        let sums = r.shade(cb, u, src, canvas: canvas, samples: n, newSky: newSky, to: pass)
        if newSky && src === full { src.dirs = nil }   // (its sky is drawn, and stays until the rays change: tracing them again makes these again)
        cb.present(drawable)
        cb.addCompletedHandler { [weak self] cb in
            let from = cb.gpuStartTime, to = cb.gpuEndTime
            self?.inFlight.signal()
            DispatchQueue.main.async {
                guard let s = self else { return }
                let t = to - max(from, s.gpuDone) + (s.r.flow.lastMs + (s.r.deep?.lastMs ?? 0)) / 1e3; s.gpuDone = to   // (frames overlap on the GPU: count only this one's share; and the gas's, 2-D and 3-D, in their own buffers)
                if let w = wanted, let c = cache {   // too little room for the gas the rays pass through: make more, and trace them again
                    let n = w.contents().load(as: UInt32.self)
                    if c === s.live { s.density = Double(n) / Double(max(c.w * c.h, 1)); s.liveArea = c.w * c.h }
                    if c.grow(n) && gen == s.traces { if c === s.full { s.rowsDone = 0 } else { s.last = nil } }
                }
                s.r.expose(s.r.reading(sums), dt: dt)
                if cfg.hot { s.r.noteRadio(sums) }
                s.gpuMs += 0.1 * (t * 1e3 - s.gpuMs)
                if settled && t > 0 && (t > s.budget * 1.07 || t < s.budget * 0.85) { s.samples = min(max(s.samples * (t > s.budget ? 0.97 : 1.01), prefs.samples), 30) }
                if traced && t > 0 {   // steer the resolution towards the time budget, quick to drop, slow to climb, so it doesn't hunt
                    let k = sqrt(s.budget / t)
                    if s.scale > top - 0.01 && k > 1.1 { s.liveSamples = min(s.liveSamples * 1.03, 24) }   // as sharp as it gets: sample more
                    else if k < 0.97 && s.liveSamples > 8 { s.liveSamples = max(s.liveSamples * 0.93, 8) }
                    else if k < 0.94 || k > 1.2 { s.scale = min(max(s.scale * (1 + 0.15 * (min(max(k, 0.5), 1.5) - 1)), 0.25), top) }
                }
            }
        }
        cb.commit()
        // an even 30 looks smoother than anything between that and 60
        let pace = wallpaper || prefs.fps <= 30 ? prefs.fps : gpuMs > 15.5 ? 30 : gpuMs < 12 ? prefs.fps : view.preferredFramesPerSecond
        if pace != view.preferredFramesPerSecond { view.preferredFramesPerSecond = pace }
        fps += 0.05 * (1 / max(dt, 1e-3) - fps)
        if Renderer.fpsLog, CACurrentMediaTime() - lastLog > 2 {   // BH_FPSLOG: the frame rate to standard output, every 2 s
            lastLog = CACurrentMediaTime(); print(String(format: "fpslog %.1f fps  GPU %.1f ms (gas %.1f, 3-D %.1f)  %d × %d", fps, gpuMs, r.flow.lastMs, r.deep?.lastMs ?? 0, src.w, src.h)); fflush(stdout)
        }
        onFrame(cam, flight, String(format: "%.0f fps   GPU %.1f ms (gas %.1f", fps, gpuMs, r.flow.lastMs) + (r.deep.map { String(format: ", 3-D %.1f", $0.lastMs) } ?? "") + String(format: ")   %d × %d", src.w, src.h) + (Renderer.verbose ? String(format: "   samples %.1f   canvas %d × %d   window %d × %d   full %d rows", n, canvas.0, canvas.1, W, H, rowsDone) + memory : ""))
    }
    /// What the GPU holds, MB: all of it, and the ray caches' records, directions and pieces (BH_STATS)
    private var memory: String {
        func mb(_ b: MTLBuffer?) -> Double { Double(b?.allocatedSize ?? 0) / 1048576 }
        func cache(_ c: RayCache?) -> String { c.map { String(format: "%.0f+%.0f+%.0f", mb($0.recs), mb($0.dirs), mb($0.pool)) } ?? "-" }
        return String(format: "   GPU memory %.0f MB (live %@, full %@)", Double(r.dev.currentAllocatedSize) / 1048576, cache(live), cache(full))
    }
}
