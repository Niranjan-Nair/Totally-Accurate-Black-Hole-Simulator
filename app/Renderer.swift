import Metal
import MetalKit
import simd

struct Uniforms {
    var C = SIMD4<Float>(), K = SIMD4<Float>(), U0 = SIMD4<Float>(), E0 = SIMD4<Float>(), E1 = SIMD4<Float>(), E2 = SIMD4<Float>()
    var view = SIMD4<Float>(), film = SIMD4<Float>(), size = SIMD4<UInt32>(), pace = SIMD4<UInt32>()
    var fine = (SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>())
    var gen = (SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>())   // 16 float4s
}

/// What the rays met, for a picture of w × h pixels. Tracing fills it; shading turns it into an image as often as you like.
let EXTRA_PIECES = 12   // (the most pieces a pixel can have room for, on average)
final class RayCache {
    let recs: MTLBuffer, used: MTLBuffer, capacity: Int
    /// where the rays that got away went: needed only to draw the sky, once, after they are traced (made again by the next trace)
    var dirs: MTLBuffer?
    private(set) var pool: MTLBuffer, room: UInt32
    var w = 0, h = 0
    private let dev: MTLDevice
    init(_ dev: MTLDevice, pixels: Int) {
        self.dev = dev; capacity = pixels
        recs = dev.makeBuffer(length: pixels * Renderer.recordSize, options: .storageModePrivate)!
        room = UInt32(pixels)   // (pieces: about one a pixel, to start with; most pictures need fewer)
        pool = dev.makeBuffer(length: max(Int(room), 1) * Renderer.pieceSize, options: .storageModePrivate)!
        used = dev.makeBuffer(length: 4, options: .storageModePrivate)!
    }
    /// How many overflow pieces the last trace asked for, room or not. Read only once the GPU is done with it.
    /// Makes room for this many, if there isn't: what didn't fit was lit then and there, in a frozen and coarser way,
    /// and shows as a patch with straight edges. Lets go of most of it if far less is needed. True if the rays have to be traced again.
    @discardableResult func grow(_ want: UInt32) -> Bool {
        let most = UInt32(capacity * EXTRA_PIECES), least = UInt32(max(capacity / 2, 1))   // (at most 252 bytes a pixel, as when three were kept in each record)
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
    static let recordSize = 24, pieceSize = 28, gasMaps = [(512, 384, 32), (768, 512, 48), (1024, 768, 64), (1536, 1024, 64)], mapW = 48, mapH = 30
    private let lib: MTLLibrary, variance: [Double], presentPSO: MTLRenderPipelineState
    private var stage: [String: MTLComputePipelineState], constants: [String: Double]   // the stages, and the constants compiled into them
    private var radial, colour: MTLBuffer
    private let rings: MTLBuffer
    private let sky, noise, swell, small, halo, bright, smear, fine: MTLTexture
    private var gas, light: MTLTexture, far = false
    private var baked: ([UInt8], MTLComputePipelineState?) = ([], nil)   // what the gas map was last made from
    var bars = 0.0
    private var frame = 0, starlight: MTLBuffer
    private var hdr: MTLTexture?, image: MTLTexture?, fresh: MTLTexture?, back: MTLTexture?
    private var meter = 0.0

    init(shaderPath: String) throws {
        dev = MTLCreateSystemDefaultDevice()!
        queue = dev.makeCommandQueue()!
        let opt = MTLCompileOptions(); opt.mathMode = .fast
        let clouds = Clouds.make(), fineBytes = dev.makeBuffer(length: FineField.NX * FineField.NY * FineField.NZ, options: .storageModeShared)!
        let fineVar = FineField.make(into: fineBytes.contents().assumingMemoryBound(to: Int8.self))
        let src = try String(contentsOfFile: shaderPath, encoding: .utf8)
        variance = clouds.variance
        constants = Renderer.constants(disc)
        let head = constants.keys.sorted().enumerated().map { "constant float \($1) [[function_constant(\($0))]];\n" }.joined()
            + "#define NTAB \(Disc.N)\nconstant float VARS[8] = { \(variance.map { "\($0)" }.joined(separator: ", ")) };\n"
            + "constant float FVARS[8] = { \(fineVar.map { "\($0 / fineVar[0])" }.joined(separator: ", ")) };\n"
        lib = try dev.makeLibrary(source: head + src, options: opt)
        stage = try Renderer.specialise(lib, constants)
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
        fine = dev.makeTexture(descriptor: fd)!   // (private: laid out in tiles, so that nearby texels in 3D are near in memory)
        do {
            let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
            b.copy(from: fineBytes, sourceOffset: 0, sourceBytesPerRow: FineField.NX, sourceBytesPerImage: FineField.NX * FineField.NY,
                   sourceSize: MTLSizeMake(FineField.NX, FineField.NY, FineField.NZ), to: fine, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOriginMake(0, 0, 0))
            b.generateMipmaps(for: fine); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        noise.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: clouds.bytes, bytesPerRow: n, bytesPerImage: n * n)

        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 256, height: 512, mipmapped: false)
        wd.storageMode = .private; wd.usage = [.shaderRead, .shaderWrite]
        swell = dev.makeTexture(descriptor: wd)!
        gas = Renderer.gasTexture(dev, Renderer.gasMaps[1]); light = gas

        // the galaxy never changes: bake it once
        let sd = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: 1024, mipmapped: true)
        sd.usage = [.shaderRead, .shaderWrite]; sd.storageMode = .private
        sky = dev.makeTexture(descriptor: sd)!
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!, bake = try dev.makeComputePipelineState(function: lib.makeFunction(name: "bakeSky", constantValues: all))
        e.setComputePipelineState(bake); e.setTexture(sky, index: 0)
        e.dispatchThreads(MTLSize(width: 1024, height: 1024, depth: 6), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.endEncoding()
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: sky); b.generateMipmaps(for: noise); b.endEncoding()
        cb.commit()
    }

    private static let kernels = ["bakeRings", "bakeGas", "bakeLight", "bakeSwell", "traceRays", "shade", "resolve", "backdrop", "haloMap", "reduce", "streakIn", "streak", "tone"]
    /// The stages with these constants compiled in. Takes a fifth of a second, and works on any thread.
    private static func specialise(_ lib: MTLLibrary, _ c: [String: Double]) throws -> [String: MTLComputePipelineState] {
        let v = MTLFunctionConstantValues()
        for (n, x) in c { var f = Float(x); v.setConstantValue(&f, type: .float, withName: n) }
        var out: [String: MTLComputePipelineState] = [:], failed: Error?; let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: kernels.count) { i in
            do { let p = try lib.device.makeComputePipelineState(function: lib.makeFunction(name: kernels[i], constantValues: v)); lock.withLock { out[kernels[i]] = p } }
            catch { lock.withLock { failed = error } }
        }
        if let e = failed { throw e }
        return out
    }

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
        }
        if c == constants { tables(); done(); return }
        cfg = old; building = true   // (the camera and the stages must agree about spacetime: the old one, until the new ones are ready)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let st = try? Renderer.specialise(lib, c)
            DispatchQueue.main.async { [self] in
                building = false
                if let st {
                    stage = st; constants = c; disc = d; cfg = s
                    tables()
                    done()
                }
                build()
            }
        }
    }

    private static func gasTexture(_ dev: MTLDevice, _ size: (Int, Int, Int), mips: Int = 6) -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = MTLPixelFormat.r16Float; (d.width, d.height, d.depth) = size; d.mipmapLevelCount = mips
        d.storageMode = .private; d.usage = [.shaderRead, .shaderWrite]
        return dev.makeTexture(descriptor: d)!
    }
    /// What the shader compiler gets to know, so it can fold it all.
    private static func constants(_ d: Disc) -> [String: Double] {
        func around(_ n: Double) -> Double { max(1, (n * 0.05 / cfg.height).rounded()) }   // (a whole number, as patterns have to meet up with themselves)
        return ["A": cfg.spin, "Q2": cfg.charge * cfg.charge, "ROUT": cfg.edge, "TAU": cfg.depth, "HR": cfg.height, "SIGMA": cfg.contrast, "ZONE": zone,
            "NPHI": around(4.1341), "NSMALL": around(9), "BIG": 1.05 * (1 - cfg.grain), "SMALL": 1.05 * cfg.grain,
            "WISP": cfg.fray, "SWELL": cfg.swell, "RIM": cfg.ragged, "GLARE": cfg.glare, "FLARE": cfg.flare, "CORONA": 0.8 * cfg.shadows, "SKY": cfg.sky, "SLEAK": Cfg.SLEAK, "TAUP": Cfg.TAUP, "RESC": Cfg.RESC,
            "RH": d.RH, "RIN": d.RIN, "EI": d.EI, "LI": d.LI, "TPEAK": d.TPEAK, "BLO": Disc.BLO, "BHI": Disc.BHI, "NSTEP": Cfg.NSTEP, "STEPMAX": Cfg.STEPMAX]
    }

    // ── per-frame state ──
    func expose(_ reading: Double, dt: Double) {   // auto-exposure, smoothed; held when there is no disc to see
        guard reading > 1e-6, reading.isFinite else { return }
        meter = meter > 0 ? exp(log(meter) + (log(reading) - log(meter)) * (1 - exp(-min(dt, 0.1) / 0.3))) : reading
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
        return u
    }

    // ── the stages ──
    /// The disc's density at this moment. Goes before everything that looks at the gas.
    func bake(_ cb: MTLCommandBuffer, _ u: Uniforms) {
        let away = length(D4(u.C)) / cfg.edge   // (C's last component is 0)
        if away > 1.65 { far = true } else if away < 1.5 { far = false }   // from afar there is time for a finer map, and the whole disc is in view
        let size = Renderer.gasMaps[min(prefs.gas + (far ? 1 : 0), Renderer.gasMaps.count - 1)]
        if gas.width != size.0 { gas = Renderer.gasTexture(dev, size) }
        var level: UInt32 = gas.width > 1024 ? 2 : gas.width > 512 ? 1 : 0   // the light needs no more detail than that
        let lw = gas.width >> level
        if light.width != lw { light = Renderer.gasTexture(dev, (lw, gas.height >> level, gas.depth >> level), mips: 1) }
        // nothing to do if the gas hasn't moved: the disc is frozen, and neither the map nor the settings have changed
        var u = u
        let same = withUnsafeBytes(of: &u.gen) { g in withUnsafeBytes(of: &u.fine) { f in Array(g) + Array(f) } } + withUnsafeBytes(of: (gas.width, gas.height, gas.depth)) { Array($0) }
        if same == baked.0 && baked.1 === stage["bakeGas"] { return }
        baked = (same, stage["bakeGas"])
        let e = cb.makeComputeCommandEncoder()!
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); e.setTexture(noise, index: 0)
        e.setComputePipelineState(stage["bakeSwell"]!); e.setTexture(swell, index: 1)
        e.dispatchThreads(MTLSize(width: swell.width, height: swell.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        var cells = SIMD3(UInt32(gas.width), UInt32(gas.height), UInt32(gas.depth))
        e.setComputePipelineState(stage["bakeRings"]!); e.setBuffer(rings, offset: 0, index: 1); e.setBytes(&cells, length: 16, index: 2)
        e.dispatchThreads(MTLSize(width: gas.width, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        e.setComputePipelineState(stage["bakeGas"]!); e.setTexture(swell, index: 2)
        e.setTexture(gas, index: 1)
        e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: gas.depth), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
        e.endEncoding()
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: gas); b.endEncoding()
        let l = cb.makeComputeCommandEncoder()!
        l.setComputePipelineState(stage["bakeLight"]!); l.setBytes(&level, length: 4, index: 1); l.setTexture(gas, index: 0); l.setTexture(light, index: 1)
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
        e.setComputePipelineState(stage["traceRays"]!)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        if c.dirs == nil { c.dirs = dev.makeBuffer(length: c.capacity * 16, options: .storageModePrivate)! }
        e.setBuffer(c.recs, offset: 0, index: 1); e.setBuffer(c.dirs, offset: 0, index: 2)
        e.setBuffer(radial, offset: 0, index: 3); e.setBuffer(colour, offset: 0, index: 4)
        e.setBuffer(c.pool, offset: 0, index: 5); e.setBuffer(c.used, offset: 0, index: 6); e.setBytes(&room, length: 4, index: 7)
        e.setTexture(gas, index: 0); e.setTexture(noise, index: 1); e.setTexture(light, index: 2)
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
        e.setBuffer(c.pool, offset: 0, index: 5)
        run(stage["shade"]!, c.w, c.h, [gas, fresh, fine, light])
        if newSky {
            e.setBuffer(starlight, offset: 0, index: 4)
            run(stage["backdrop"]!, c.w, c.h, [sky, back])
        }
        run(stage["resolve"]!, c.w, c.h, [fresh, back, hdr])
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
    /// Lets go of the picture's textures and the gas map (made again, at the size wanted, by the next frame)
    func releaseCanvas() {
        image = nil; hdr = nil; fresh = nil; back = nil
        gas = Renderer.gasTexture(dev, (8, 8, 8), mips: 1); light = gas; baked = ([], nil)
    }
    /// brightness-weighted mean brightness of the gas, raised by how much of the frame it lights up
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
    private var gpuDone = 0.0, liveSamples = 8.0, liveWanted: UInt32 = 0
    private var gpuMs = 0.0, fps = 60.0, samples = 9.0, shown: RayCache?
    private let inFlight = DispatchSemaphore(value: 2)
    private static let maxScale = 0.8

    init(_ r: Renderer, wallpaper: Bool = false) {
        self.r = r; self.wallpaper = wallpaper
    }
    func show(_ s: Settings, from f: Flight? = nil) {
        if let f { next = f }
        r.apply(s) { [weak self] in
            guard let v = self else { return }
            if let f = v.next { v.flight = f; v.next = nil }
            if v.hole != D2(cfg.spin, cfg.charge) {   // a different spacetime: a fall can't carry on in it, and the horizon may have come closer
                v.hole = D2(cfg.spin, cfg.charge)
                if v.flight.mode != .free { v.flight = Flight() }
            }
            let l = length(v.flight.P), least = v.r.disc.RH + 0.6
            if v.flight.mode == .free && l < least { v.flight.P *= least / l }
            v.finished = 0
        }
    }
    func restart() { live = nil; full = nil; last = nil; finished = 0 }
    /// Lets go of everything that only this view needs, so it holds no memory while it isn't drawing; the next frame makes it all again
    func release() { restart(); shown = nil; r.releaseCanvas() }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) { restart() }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = now - clock; clock = now
        flight.step(dt, input(), r.disc)
        let wide = cfg.wide || flight.sling ? 1.0 : 0.0
        r.bars += (wide - r.bars) * (1 - exp(-min(dt, 0.1) / 0.5)); if abs(wide - r.bars) < 0.002 { r.bars = wide }
        if !paused { time += min(dt, 0.1) * cfg.speed * pace }
        guard view.window?.occlusionState.contains(.visible) == true || (wallpaper && !ready) else { return }   // don't burn battery unseen
        let W = Int(view.drawableSize.width), H = Int(view.drawableSize.height)
        guard W > 16, H > 16 else { return }
        inFlight.wait()
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let cb = r.queue.makeCommandBuffer() else { inFlight.signal(); return }

        let cam = flight.camera()
        let u = r.uniforms(cam, time: time, refWidth: Double(view.bounds.width))
        let fit = min(1, sqrt(pixels / Double(W * H))), FW = Int(Double(W) * fit), FH = Int(Double(H) * fit)
        // the wallpaper's camera holds still, so its quick live picture is only seen for a moment before the full one replaces it:
        // it needn't be sharper than that, and once the full one is up it isn't needed at all
        let top = wallpaper ? min(Viewport.maxScale, fit) : Viewport.maxScale
        scale = min(scale, top)
        r.bake(cb, u)
        var traced = false, wanted: MTLBuffer?, fullDone = false
        var like = cfg; like.exposure = lit.exposure; like.glare = lit.glare; like.speed = lit.speed; like.flare = lit.flare; like.grain35 = lit.grain35; like.wide = lit.wide   // (these don't change what the rays meet)
        // made only when there are rays to trace: once the wallpaper has its full picture up, it lets this go
        if live == nil && (flight != last || like != lit || rowsDone < FH) { live = RayCache(r.dev, pixels: Int(Double(W * H) * top * top) + W + H); last = nil }
        if flight != last || like != lit {
            last = flight; lit = like; still = 0; rowsDone = 0; traced = true
            let live = live!
            live.w = Int(Double(W) * scale); live.h = Int(Double(H) * scale)
            wanted = r.trace(cb, u, into: live, rows: 0..<live.h)
            traces += 1
        } else {
            still += 1
            if still > 5 && rowsDone < FH, let live {
                if full == nil { full = RayCache(r.dev, pixels: FW * FH) }
                full!.w = FW; full!.h = FH
                if rowsDone == 0 { full!.grow(UInt32(Double(liveWanted) * Double(FW * FH) / Double(max(live.w * live.h, 1)) * 1.1)) }   // as much room as the live rays needed, for as many more
                let n = min(FH - rowsDone, max(8, live.w * live.h / FW / 2))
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
        if wallpaper && settled && finished == 1 { self.live = nil }   // (made again if the view changes)
        // the picture's textures need only be as big as the picture can get: no bigger than the window, nor than the most traced
        let canvas = wallpaper ? (min(W, max(FW, Int(Double(W) * top) + 1)), min(H, max(FH, Int(Double(H) * top) + 1))) : (W, H)
        let sums = r.shade(cb, u, src, canvas: canvas, samples: n, newSky: newSky, to: pass)
        if newSky && src === full { src.dirs = nil }   // (its sky is drawn, and stays until the rays change: tracing them again makes these again)
        cb.present(drawable)
        cb.addCompletedHandler { [weak self] cb in
            let from = cb.gpuStartTime, to = cb.gpuEndTime
            self?.inFlight.signal()
            DispatchQueue.main.async {
                guard let s = self else { return }
                let t = to - max(from, s.gpuDone); s.gpuDone = to   // (frames overlap on the GPU: count only this one's share)
                if let w = wanted, let c = cache {   // too little room for the gas the rays pass through: make more, and trace them again
                    let n = w.contents().load(as: UInt32.self)
                    if c === s.live { s.liveWanted = n }
                    if c.grow(n) && gen == s.traces { if c === s.full { s.rowsDone = 0 } else { s.last = nil } }
                }
                s.r.expose(s.r.reading(sums), dt: dt)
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
        onFrame(cam, flight, String(format: "%.0f fps   GPU %.1f ms   %d × %d", fps, gpuMs, src.w, src.h))
    }
}
