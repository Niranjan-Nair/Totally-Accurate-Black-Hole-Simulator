// The GPU renderer: compiles the shaders, holds their textures and buffers, and encodes each stage of a frame (bake, trace, shade).
import Foundation
import simd
import KerrPhysics

final class Renderer {
    static var zone: Double { max(0.45, log(settings.edge) / 6.66) }   // eight of these, in ln r, have to reach the outer edge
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
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 1, height: 1, mipmapped: false)

        d.storageMode = .private
        return dev.makeTexture(descriptor: d)!
    }()

    var deepOrBlank: MTLTexture { settings.deep ? deepMap ?? blank2D : blank2D }
    lazy var blank4: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)

        d.storageMode = .private
        return dev.makeTexture(descriptor: d)!
    }()

    var deepFieldOrBlank: MTLTexture { settings.deep ? deepField ?? blank4 : blank4 }
    var deepField: MTLTexture?   // the 3-D gas's field, averaged through the height, over its ring's rms (r, φ, z): for the radio view
    /// The radio view's gas, simulated (GRMHD), as textures, and how it is to be read; nil: the formulas' flow
    var radioGas: (views: [MTLTexture], how: GRMHD.Shown)?
    private(set) var radio: RadioGas?                        // … running, in the app
    private var radioFor: D2?, radioClock = 0.0, making = false   // the hole it is for; when it last moved on
    var deep: MHDDisc?, deepMap: MTLTexture?   // the 3-D gas (Settings.deep) and its density map: n_r × 4 n_φ, density over its ring's mean
    private var markMap: MTLTexture?
    private var baked: ([UInt8], MTLComputePipelineState?) = ([], nil)   // what the gas map was last made from
    var bars = 0.0
    private var frame = 0, starlight: MTLBuffer
    private(set) var hdr: MTLTexture?
    private var image: MTLTexture?, fresh: MTLTexture?, back: MTLTexture?
    private var meter = 0.0

    /// shaders: the folder of Metal files (Resources/Shaders), compiled as one text in the order of their names; on Vulkan, of their SPIR-V
    init(shaders: URL) throws {
        dev = systemGPU()
        queue = dev.makeCommandQueue()!

        // The two noise fields come out the same every time (fixed seeds): made once, then read from the caches folder
        let clouds: (bytes: [Int8], variance: [Double])

        if let c = Renderer.readCache("clouds-v1", Clouds.N * Clouds.N * Clouds.N) {
            clouds = (c.bytes.withUnsafeBytes { Array($0.bindMemory(to: Int8.self)) }, c.variance)
        } else {
            clouds = Clouds.make()
            Renderer.writeCache("clouds-v1", clouds.variance, clouds.bytes.withUnsafeBytes { Data($0) })
        }

        let bc = Renderer.compressFine && dev.supportsBCTextureCompression
        let fineLevels = (0..<8).reduce(0) { n, l in n + ((FineField.NX >> l) + 3) / 4 * (((FineField.NY >> l) + 3) / 4) * max(FineField.NZ >> l, 1) * 8 }
        let fineCached = bc ? Renderer.readCache(Renderer.fineCache, fineLevels) : nil
        let fineBytes = dev.makeBuffer(length: fineCached == nil ? FineField.NX * FineField.NY * FineField.NZ : 1, options: .storageModeShared)!
        let fineVar = fineCached?.variance ?? FineField.make(into: fineBytes.contents().assumingMemoryBound(to: Int8.self))

        variance = clouds.variance
        constants = Renderer.constants(disc)

        let t0 = Date()

        #if VULKAN
        var same: [String: Float] = [:]   // (scripts/vulkan-shaders.py declares them all)

        for i in 0..<8 {
            same["VAR\(i)"] = Float(variance[i])
            same["FVAR\(i)"] = Float(fineVar[i] / fineVar[0])
        }

        lib = try dev.makeLibrary(URL: shaders, constants: same)
        #else
        let opt = MTLCompileOptions()
        opt.mathMode = .fast

        let head = constants.keys.sorted().enumerated().map { "constant float \($1) [[function_constant(\($0))]];\n" }.joined()
            + "#define NTAB \(Disc.N)\nconstant float VARS[8] = { \(variance.map { "\($0)" }.joined(separator: ", ")) };\n"
            + "constant float FVARS[8] = { \(fineVar.map { "\($0 / fineVar[0])" }.joined(separator: ", ")) };\n"

        lib = try dev.makeLibrary(source: head + Renderer.shaderSource(shaders), options: opt)
        #endif

        let t1 = Date()
        stage = try Renderer.specialise(lib, constants)
        if Renderer.verbose { print(String(format: "shaders: library %.0f ms, kernels %.0f ms", t1.timeIntervalSince(t0) * 1000, Date().timeIntervalSince(t1) * 1000)) }

        let all = MTLFunctionConstantValues()

        for (n, x) in constants {
            var f = Float(x)
            all.setConstantValue(&f, type: .float, withName: n)
        }

        let d = MTLRenderPipelineDescriptor()

        d.vertexFunction = try lib.makeFunction(name: "fullscreen", constantValues: all)
        d.fragmentFunction = try lib.makeFunction(name: "present", constantValues: all)
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        presentPSO = try dev.makeRenderPipelineState(descriptor: d)

        let rt = disc.radialTable, ct = disc.colourTable(tint: settings.tint), st = disc.colourTable(tint: 0)

        starlight = dev.makeBuffer(bytes: st, length: st.count * 16)!
        radial = dev.makeBuffer(bytes: rt, length: rt.count * 4)!
        rings = dev.makeBuffer(length: Renderer.gasMaps.last!.0 * 176, options: .storageModePrivate)!   // (a Ring each)
        colour = dev.makeBuffer(bytes: ct, length: ct.count * 16)!

        let hd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Renderer.mapW, height: Renderer.mapH, mipmapped: false)

        hd.usage = [.shaderRead, .shaderWrite]
        hd.storageMode = .private
        halo = dev.makeTexture(descriptor: hd)!
        small = dev.makeTexture(descriptor: hd)!
        (hd.width, hd.height) = (64, 72)
        bright = dev.makeTexture(descriptor: hd)!
        smear = dev.makeTexture(descriptor: hd)!

        let nd = MTLTextureDescriptor(), n = Clouds.N

        nd.textureType = .type3D
        nd.pixelFormat = .r8Snorm
        (nd.width, nd.height, nd.depth) = (n, n, n)
        nd.mipmapLevelCount = 8
        nd.storageMode = .shared
        nd.usage = .shaderRead
        noise = dev.makeTexture(descriptor: nd)!

        let fd = MTLTextureDescriptor()

        fd.textureType = .type3D
        fd.pixelFormat = .r8Snorm
        (fd.width, fd.height, fd.depth) = (FineField.NX, FineField.NY, FineField.NZ)
        fd.mipmapLevelCount = 8
        fd.storageMode = .private
        fd.usage = .shaderRead

        if let c = fineCached { fine = Renderer.uploadBC4(dev, queue, c.bytes) } else {
        let fine8 = dev.makeTexture(descriptor: fd)!   // (private: laid out in tiles, so that nearby texels in 3D are near in memory)

        #if VULKAN
        fine8.replaceVolume(withBytes: fineBytes.contents())
        #else
        do {
            let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!

            b.copy(from: fineBytes, sourceOffset: 0, sourceBytesPerRow: FineField.NX, sourceBytesPerImage: FineField.NX * FineField.NY,
                   sourceSize: MTLSizeMake(FineField.NX, FineField.NY, FineField.NZ), to: fine8, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOriginMake(0, 0, 0))
            b.generateMipmaps(for: fine8)
            b.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
        #endif

        if bc {
            let (t, data) = Renderer.bc4(dev, queue, fine8)

            fine = t
            Renderer.writeCache(Renderer.fineCache, fineVar, data)
        } else {
            fine = fine8
        }
        }

        #if VULKAN
        noise.replaceVolume(withBytes: clouds.bytes)
        #else
        noise.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: clouds.bytes, bytesPerRow: n, bytesPerImage: n * n)
        #endif

        // (each ring's mean Σ, |B| and inflow, read back for the corona; and its mean v_r, v_φ)
        flow = FlowGrid(dev)
        flowRows = dev.makeBuffer(length: FlowGrid.H * 20, options: .storageModeShared)!

        let nd2 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: 512, height: 512, mipmapped: true)

        nd2.usage = .shaderRead
        nd2.storageMode = .shared
        flowNoise = dev.makeTexture(descriptor: nd2)!
        flowNoise.replace(region: MTLRegionMake2D(0, 0, 512, 512), mipmapLevel: 0, withBytes: Noise.fbmTexture(size: 512), bytesPerRow: 1024)

        // (the swelling and the ragged rim; and the 2-D flow's motions, as fine as its grid: see bakeSwell)
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 384, height: 768, mipmapped: false)

        wd.storageMode = .private
        wd.usage = [.shaderRead, .shaderWrite]
        swell = dev.makeTexture(descriptor: wd)!
        gas = Renderer.gasTexture(dev, Renderer.gasMaps[1])
        light = gas

        // the real sky: the Milky Way panorama, and the star catalogue binned on the faces of a cube
        galaxy = try pictureTexture(dev, queue, resource("milkyway", "jpg"))

        let grid = try Stars.build(url: resource("stars", "bin"), perLuminance: false)   // (ln flux: the shader multiplies by Y(gT)/Y(T))
        starCount = grid.count
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: grid.width, height: grid.height, mipmapped: false)

        td.usage = .shaderRead
        td.storageMode = .shared
        stars = dev.makeTexture(descriptor: td)!
        stars.replace(region: MTLRegionMake2D(0, 0, grid.width, grid.height), mipmapLevel: 0, withBytes: grid.texels, bytesPerRow: grid.width * 16)

        let ctab = Spectrum.colourTemperatureTable(), rot = Renderer.skyRotation()
        var sp = [Float](repeating: 0, count: 80)
        for i in 0..<3 { for j in 0..<3 { sp[i * 4 + j] = Float(rot[i][j]) } }
        for i in 0..<64 { sp[12 + i] = Float(ctab.lnT[i]) }

        // gains as the Rust renderer's
        sp[76] = Float(ctab.x0)
        sp[77] = Float(ctab.x1)
        sp[78] = 1.6e-7
        sp[79] = 0.075
        skyParams = dev.makeBuffer(bytes: sp, length: sp.count * 4)!

        let cb = queue.makeCommandBuffer()!
        let b = cb.makeBlitCommandEncoder()!

        #if !VULKAN
        b.generateMipmaps(for: noise)
        #endif
        b.generateMipmaps(for: flowNoise)
        b.endEncoding()

        cb.commit()
    }

    /// The shader files' text, joined in the order of their names
    static func shaderSource(_ folder: URL) throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "metal" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: folder.path]) }

        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    /// Simulation axes to equatorial (ICRS) ones, as rows: the galactic centre a little to the side of the hole in the opening view, the
    /// Milky Way across the frame on a diagonal (render.rs sky_rotation)
    static func skyRotation() -> [[Double]] {
        func dir(_ ra: Double, _ dec: Double) -> D3 {
            let (r, d) = (ra * .pi / 180, dec * .pi / 180)
            return D3(cos(d) * cos(r), cos(d) * sin(r), sin(d))
        }

        let c1 = dir(266.405, -28.936), c2 = dir(192.859, 27.128), c3 = cross(c1, c2)   // galactic centre, north galactic pole
        let b1 = normalize(D3(0.42, 1.0, -0.10)), hint = D3(-0.45, 0, 0.9), b2 = normalize(hint - dot(hint, b1) * b1), b3 = cross(b1, b2)
        let b = [b1, b2, b3], c = [c1, c2, c3]
        var m = [[Double]](repeating: [0, 0, 0], count: 3)

        for i in 0..<3 {
            for j in 0..<3 {
                for k in 0..<3 {
                    let x: Double = c[k][i] * b[k][j]
                    m[i][j] += x
                }
            }
        }

        return m
    }

    private static let kernels = ["stepFlow", "stepFlowT", "shiftFlow", "flowRate", "flowMeans", "bakeRings", "bakeMarks", "bakeGas", "bakeGasCol", "bakeLight", "bakeSwell", "traceRays", "traceHot", "traceGas", "shade", "resolve", "backdrop", "haloMap", "reduce", "streakIn", "streak", "beamIn", "beamSpread", "tone"]
    private static let appleKernels = ["appleLight", "appleTiles", "apples"]   // (compiled when the first apple is let go)

    /// The stages with these constants compiled in. Takes a fifth of a second, and works on any thread.
    private static func specialise(_ lib: MTLLibrary, _ c: [String: Double], _ kernels: [String] = Renderer.kernels) throws -> [String: MTLComputePipelineState] {
        let v = MTLFunctionConstantValues()

        for (n, x) in c {
            var f = Float(x)
            v.setConstantValue(&f, type: .float, withName: n)
        }

        var out: [String: MTLComputePipelineState] = [:], failed: Error?
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: kernels.count) { i in
            do {
                let p = try lib.device.makeComputePipelineState(function: lib.makeFunction(name: kernels[i], constantValues: v))
                lock.withLock { out[kernels[i]] = p }
            }
            catch { lock.withLock { failed = error } }
        }
        if let e = failed { throw e }
        if Env.isSet("BH_PSO") { for (k, p) in out.sorted(by: { $0.key < $1.key }) { print(k, p.maxTotalThreadsPerThreadgroup, p.threadExecutionWidth, p.staticThreadgroupMemoryLength) } }

        return out
    }

    static var tiled = true
    static var staleSign = Double(Env.string("BH_STALESIGN") ?? "-1") ?? 1
    static var reuse = !CommandLine.arguments.contains("--noreuse")
    private var reused = false, bakedShape: [UInt8] = []
    private(set) var mapTime: Float = 0
    static var columns = !CommandLine.arguments.contains("--nocolumns")   // bakeGasCol: a thread a column of the gas map
    static let verbose = Env.isSet("BH_STATS")
    static let fpsLog = Env.isSet("BH_FPSLOG")

    #if VULKAN
    private static let fineCache = "fine-bc4-v2"   // (v1's smaller levels could be wrong: scaled by the driver, see replaceVolume)
    #else
    private static let fineCache = "fine-bc4-v1"
    #endif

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
                b.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
            }

            let bw = (w + 3) / 4, bh = (h + 3) / 4, blocks = dev.makeBuffer(length: bw * bh * z * 8, options: .storageModeShared)!
            let px = raw.contents().assumingMemoryBound(to: Int8.self), bp = blocks.contents().assumingMemoryBound(to: UInt64.self)

            DispatchQueue.concurrentPerform(iterations: z) { k in
                var v = [Int8](repeating: 0, count: 16)
                for by in 0..<bh { for bx in 0..<bw {
                    var hi = Int8.min, lo = Int8.max

                    for t in 0..<16 {
                        let x = min(bx * 4 + t % 4, w - 1), y = min(by * 4 + t / 4, h - 1), e = max(px[(k * h + y) * w + x], -127)

                        v[t] = e
                        hi = max(hi, e)
                        lo = min(lo, e)
                    }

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
        let d = MTLTextureDescriptor()

        d.textureType = .type3D
        d.pixelFormat = .bc4_rSnorm
        (d.width, d.height, d.depth) = (FineField.NX, FineField.NY, FineField.NZ)
        d.mipmapLevelCount = 8
        d.storageMode = .private
        d.usage = .shaderRead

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

        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return out
    }

    // A cache file: its variances (8 doubles), then its bytes. Read only if it is exactly the size expected.
    private static var cacheDir: URL { Saved.caches }

    static func readCache(_ name: String, _ count: Int) -> (variance: [Double], bytes: Data)? {
        guard let d = try? Data(contentsOf: cacheDir.appendingPathComponent(name + ".bin")), d.count == 64 + count else { return nil }

        let v = d.prefix(64).withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }
        return (v, d.subdata(in: 64..<d.count))
    }

    static func writeCache(_ name: String, _ variance: [Double], _ bytes: Data) {
        guard variance.count == 8 else { return }

        var d = variance.withUnsafeBytes { Data($0) }

        d.append(bytes)

        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? d.write(to: cacheDir.appendingPathComponent(name + ".bin"), options: .atomic)
    }   // the step from a tile in threadgroup memory (stepFlowT)

    var flowPSO: MTLComputePipelineState { stage[Renderer.tiled ? "stepFlowT" : "stepFlow"]! }
    var shiftPSO: MTLComputePipelineState { stage["shiftFlow"]! }
    var ratePSO: MTLComputePipelineState { stage["flowRate"]! }
    private var wanted: (Settings, () -> Void)?, building = false

    /// Puts new settings into effect, at once if nothing needs compiling. If they change faster than that, only the latest count.
    func apply(_ s: Settings, done: @escaping () -> Void) {
        wanted = (s.sane, done)
        build()
    }

    private func build() {
        guard !building, let (s, done) = wanted else { return }

        wanted = nil

        let old = settings
        settings = s
        let d = Disc(), c = Renderer.constants(d), rt = d.radialTable, ct = d.colourTable(tint: settings.tint), sl = d.colourTable(tint: 0)

        func tables() {
            radial = dev.makeBuffer(bytes: rt, length: rt.count * 4)!
            colour = dev.makeBuffer(bytes: ct, length: ct.count * 16)!
            starlight = dev.makeBuffer(bytes: sl, length: sl.count * 16)!
            applesLit = false
        }

        if c == constants {
            tables()
            done()
            return
        }

        let fruit = stage["apples"] != nil

        // (the camera and the stages must agree about spacetime: the old one, until the new ones are ready)
        settings = old
        building = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let st = try? Renderer.specialise(lib, c, Renderer.kernels + (fruit ? Renderer.appleKernels : []))
            DispatchQueue.main.async { [self] in
                building = false
                if let st {
                    if old.spin != s.spin || old.charge != s.charge || old.edge != s.edge || old.height != s.height || old.plunge != s.plunge { flow.dirty = true }

                    stage = st
                    constants = c
                    disc = d
                    settings = s
                    tables()
                    done()
                }

                build()
            }
        }
    }

    private static func gasTexture(_ dev: MTLDevice, _ size: (Int, Int, Int), mips: Int = 6, format: MTLPixelFormat = .rg16Float) -> MTLTexture {   // (rg: density, and where markers are)
        let d = MTLTextureDescriptor()

        d.textureType = .type3D
        d.pixelFormat = format
        (d.width, d.height, d.depth) = size
        d.mipmapLevelCount = mips
        d.storageMode = .private
        d.usage = [.shaderRead, .shaderWrite]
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

                if s < score {
                    score = s
                    best = (N, m, n)
                }
            } }
        }

        let t = D3(Double(best.N), Double(best.m), Double(best.n)), e = simd_normalize(t)
        let v = D3(0.3090170, 0.9510565, 0.4142136), r = simd_normalize(v - simd_dot(v, e) * e), up = simd_cross(e, r)

        return [t.x, t.y, t.z, r.x, r.y, r.z, up.x, up.y, up.z]
    }

    private static func constants(_ d: Disc) -> [String: Double] {
        // the jets' light (KerrPhysics Jet): only with a gas supply, whose Ṁ sets their power with the flux and the spin
        let P = settings.supply > 0 && !settings.hot ? Jet.power(supply: settings.supply, a: settings.spin, q: settings.charge, flux: settings.holeFlux) : 0

        // … and in the radio view, the same jets at NU (instead of the sheath the hot flow's own model gives it)
        let Pr = settings.supply > 0 && settings.hot ? Jet.power(supply: settings.supply, a: settings.spin, q: settings.charge, flux: settings.holeFlux) : 0
        let radio = Jet.radioScales(power: Pr, rH: d.RH, omegaF: Jet.fieldOmega(a: settings.spin, q: settings.charge), mSun: settings.mass)
        let jet = P > 0 ? Jet.intensityScale(power: P, rH: d.RH, omegaF: Jet.fieldOmega(a: settings.spin, q: settings.charge), mSun: settings.mass) * d.perInverseLambda : D3()
        var k: [String: Double] = ["A": settings.spin, "Q2": settings.charge * settings.charge, "ROUT": settings.edge, "TAU": settings.depth, "HR": settings.height, "STALESIGN": Renderer.staleSign, "HPROF": d.state?.thinDisc == true || (settings.supply == 0 && settings.profile) ? 1 : 0, "HJ": settings.torque, "HFLOOR": 0.005, "HPEAK": d.state.map { Accretion.thickness($0, a: settings.spin, q: settings.charge, cap: 10) } ?? settings.height, "SIGMA": settings.contrast, "ZONE": zone,
            "BIG": 1.05 * (1 - settings.grain), "SMALL": 1.05 * settings.grain,
            "WISP": settings.fray, "FLOW": settings.flow, "SWELL": settings.swell, "RIM": settings.ragged, "GLARE": settings.glare, "FLARE": settings.flare, "CORONA": settings.supply > 0 ? Accretion.coronaHeating(eddington: settings.light) : 0.8 * settings.shadows, "SKY": settings.sky, "TAUP": Tuning.plungeOpacity, "RESC": max(Tuning.escapeRadius, 1.3 * settings.edge + 20),
            "RH": d.RH, "RIN": d.RIN, "RTR": d.RTR, "MDOT": d.MDOT, "EI": d.EI, "LI": d.LI, "TPEAK": d.TPEAK, "BLO": Disc.BLO, "BHI": Disc.BHI, "NSTEP": Tuning.stepPerDistance, "STEPMAX": Tuning.longestStep,
            "HOT": settings.hot ? 1 : 0, "SHEATHW": Env.double("BH_SHEATHW") ?? 5, "SIGCUT": Env.double("BH_SIGCUT") ?? 0, "SHEATHZ": Env.double("BH_SHEATHZ") ?? 0, "HOTSTEP": Env.double("BH_HOTSTEP") ?? 0.1, "HOTRMIN": Env.double("BH_HOTRMIN") ?? 0, "HOTRMAX": Env.double("BH_HOTRMAX") ?? 30, "NOHOT": !Env.isSet("BH_NOHOT") ? 0 : 1, "HOTCOUNT": !Env.isSet("BH_HOTCOUNT") ? 0 : 1, "FARADAY": !Env.isSet("BH_NOFARADAY") ? 1 : 0, "MAGNET": settings.magnet > 0 ? 1 : 0, "DEEP": settings.deep ? 1 : 0, "LINES": settings.magnet > 0 && settings.fieldLines ? 1 : 0, "NU": settings.nu, "NE0": settings.ne0, "HOTOUT": d.state.map { $0.hotFlow || !$0.thinDisc ? d.RTR : 0 } ?? 1e9, "HOTH": settings.hotH, "BETA0": settings.beta0, "RHIGH": settings.rHigh, "RLOW": 1,
            "JET": settings.supply > 0 ? 0 : settings.jet * Synchrotron.bzPower(a: settings.spin, q: settings.charge), "RG": Synchrotron.rgSun * settings.hotMass, "OMH": Kerr.horizonOmega(a: settings.spin, q: settings.charge),
            "JETON": jet.x > 0 ? 1 : 0, "RJET": Pr > 0 ? 1 : 0, "LNJ0": radio.lnJ, "LNB0": radio.lnB, "LNCJ": log(Jet.cj), "LNCA": log(Jet.ca), "JETX": jet.x, "JETY": jet.y, "JETZ": jet.z, "OMF": Jet.fieldOmega(a: settings.spin, q: settings.charge), "GMAX": Jet.gammaMax, "JZ0": Jet.zFrom, "JZ1": Jet.zTo,
            "SPOT": settings.spot, "SPOTR": max(settings.spotR, d.RIN), "POL": settings.pol ? 1 : 0, "PITCH": settings.pitch * .pi / 180, "VERT": settings.vert, "HTURB": settings.hotTurb, "TBREF": settings.tbRef * 1e-9]

        // where the clumps' noise is read: once round the orbit, the big clumps cover 4.1341 / (h/r / 0.05) of the noise's periods, the
        // small eddies 9 (Renderer.winding)
        for (name, w) in [("B", Renderer.winding(4.1341 * 0.05 / settings.height)), ("S", Renderer.winding(9 * 0.05 / settings.height))] {
            for (i, x) in w.enumerated() { k[name + ["TX", "TY", "TZ", "RX", "RY", "RZ", "VX", "VY", "VZ"][i]] = x }
        }
        if Env.isSet("BH_CONST") { print(k.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")) }   // (to see what the shader was told)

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

        e.setComputePipelineState(stage["flowMeans"]!)
        e.setTexture(flow.now, index: 0)
        e.setBuffer(flowRows, offset: 0, index: 0)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 1)
        e.dispatchThreads(MTLSize(width: FlowGrid.H, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        e.endEncoding()
    }

    /// Notes the inflow at the grid's inner edge (Ṁ there, from the last measurement). The newest note follows the present every
    /// frame, and is kept once it is 0.25 M past the one before it: 8192 notes then reach back the 2000 M the jets' echo needs, and the
    /// echo's newest part moves on every frame (with the last note made only every 0.25 M, it held, then stepped, every few frames)
    func noteInflow() {
        guard flow.time > (inflow.last?.t ?? -1) else { return }

        let p = flowRows.contents().bindMemory(to: Float.self, capacity: FlowGrid.H * 3), v = Double(p[2 * FlowGrid.H + 2])
        guard v.isFinite else { return }

        let n = inflow.count

        if n >= 2 && inflow[n - 1].t - inflow[n - 2].t < 0.25 {
            inflow[n - 1] = (flow.time, v)
        } else {
            inflow.append((flow.time, v))
        }

        if inflow.count > 8192 { inflow.removeFirst(inflow.count - 8192) }
    }

    /// The inflow at `back` M before the flow's present, next to its mean over the last 600 M (1 without enough of it)
    var inflowMean: Double {
        guard inflow.count > 16, let now = inflow.last?.t else { return 0 }

        var sum = 0.0, n = 0

        for e in inflow.reversed() {
            if e.t <= now - 600 { break }

            sum += e.mdot
            n += 1
        }

        return n > 0 ? sum / Double(n) : 0
    }

    /// The inflow at the disc's time t, next to its mean (1 without one): between records, interpolated; before the first and after
    /// the last, held at them. (Read from the present: records come 0.25 M or more apart, every other frame at a slow clock, and an
    /// echo read back from the last record stood still between records, then jumped; parts of the disc whose light left before the
    /// record began snapped from 1 to the record as it reached back to them.)
    func inflowAt(_ t: Double, mean: Double) -> Double {
        guard mean > 0, let first = inflow.first, let last = inflow.last else { return 1 }
        func ratio(_ mdot: Double) -> Double { min(max(mdot / mean, 0.1), 4) }
        if t <= first.t { return ratio(first.mdot) }
        if t >= last.t { return ratio(last.mdot) }

        // (the last at or before t, by halving: the record is in time order, and this runs 1024 times a frame)
        var lo = 0, hi = inflow.count - 1

        while lo < hi {
            let m = (lo + hi + 1) / 2
            if inflow[m].t <= t { lo = m } else { hi = m - 1 }
        }

        let a = inflow[lo], b = inflow[lo + 1]

        return ratio(a.mdot + (b.mdot - a.mdot) * (t - a.t) / (b.t - a.t))
    }

    func uniforms(_ c: Cam, time: Double, refWidth: Double) -> Uniforms {
        func f(_ v: D4) -> SIMD4<Float> { SIMD4<Float>(v) }
        var u = Uniforms()

        u.C = f(D4(c.C, 0))
        u.K = f(D4(c.K, c.f))
        u.U0 = f(-c.uo)

        // What light takes to get here from 6 M (straight out, Kerr–Schild time, no spin). The hot flow is seen that much later: there is only
        // the gas as it is now to wind back, and 1000 M of orbits, faster further in, would wind its field into noise
        let far = length(c.C)
        u.stale.y = far > 6 ? Float(far - 6 + 4 * log((far - 2) / 4)) : 0
        u.E0 = f(c.dir(c.vF))

        let R = c.us * c.dir(c.vR), U = c.us * c.dir(c.vU), cr = cos(settings.roll), sr = sin(settings.roll)

        u.E1 = f(cr * R + sr * U)
        u.E2 = f(cr * U - sr * R)
        u.view = f(D4(c.us, sin(c.az), cos(c.az), c.az))

        func generations(_ life: Double, _ from: Double) -> [Float] {   // life and age at birth in radians of orbit
            var gen = [Float]()

            for j in 0..<8 { for k in 0..<2 {
                let om = circularOrbit(max(exp(Double(j) * Renderer.zone), disc.RIN)).x, t = time * om / life + 0.5 * Double(k) + 0.618 * Double(j), g = floor(t)

                func h(_ a: Double) -> Double {
                    let x = sin(g * 12.9898 + Double(j * 2 + k) * 78.233 + a) * 43758.5453
                    return x - floor(x)
                }

                gen += [Float(h(0)), Float(h(4)), Float(sin(.pi * (t - g))), Float((from + life * (t - g)) / om)]
            } }

            return gen
        }

        // big clumps last 4.5 radians of orbit, long enough to be sheared to the measured shape on average; small eddies, a fraction of that
        withUnsafeMutableBytes(of: &u.gen) { d in generations(4.5, 0.3).withUnsafeBytes { d.copyMemory(from: $0) } }
        withUnsafeMutableBytes(of: &u.fine) { d in generations(1.3, 0.2).withUnsafeBytes { d.copyMemory(from: $0) } }
        u.film = SIMD4(Float(settings.exposure * 1.4 / (meter > 0 ? meter : 1)), Float(refWidth), c.fall ? 1 : 0, Float(time))   // (w: the disc's clock, for its finest eddies)
        noteInflow()   // (what the last frame measured)

        let mean = inflowMean

        if mean > 0 {   // (lights the corona's echo on the disc, and the jets' knots)   // the corona's flicker, going back in time far enough to reach the far side of the disc
            // (each slot the mean over its width: a wide disc's table is coarser than the flicker, and point samples would alias it)
            let sp = max(2, 2.2 * settings.edge / 63), jsp = 2000.0 / 63   // (the jets: as far back as the record goes)

            // (faded in over the 16 M from the 17th note, when the record first has a mean, rather than switched on at once; by the
            // disc's clock, as a fade by the count of notes would step with them)
            let settle = min(1, max(0, (time - inflow[16].t) / 16))

            func table(_ sp: Double) -> [Float] {
                var v = [Float](repeating: 1, count: 64)

                for k in 0..<64 {
                    var sum = 0.0

                    for j in 0..<8 {
                        let back: Double = (Double(k) + (Double(j) - 3.5) / 8) * sp
                        sum += inflowAt(time - back, mean: mean)
                    }

                    v[k] = Float(1 + (sum / 8 - 1) * settle)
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
    /// Whether the radio view's flow is to be simulated: it is a hot one, all the way in and out.
    var simulatesRadio: Bool { settings.hot && settings.hotSim && (disc.state.map { $0.hotFlow || !$0.thinDisc } ?? true) }

    /// Whether that gas is still being loaded, for a hole just chosen: there is nothing true to show until it is
    var awaitsRadio: Bool { simulatesRadio && making && radio == nil }

    /// GPU time the disc's gas, 2-D and 3-D, takes of a frame. None with the simulated hot flow up: they stand still then (bake), and what they
    /// last took is no part of it
    var gasMs: (flow: Double, deep: Double) { settings.hot && radioGas != nil ? (0, 0) : (flow.lastMs, deep?.lastMs ?? 0) }

    /// The app's simulated gas, on by a frame; on a hole it can't do, the formulas' flow shows. speed: M a second, 0: paused
    func runRadioGas(_ cb: MTLCommandBuffer, speed: Double) {
        let hole = D2(settings.spin, settings.charge), now = CACurrentMediaTime(), dt = min(now - radioClock, 0.25)   // (the wallpaper draws a few frames a second)

        radioClock = now

        guard simulatesRadio else {
            radio = nil
            radioGas = nil
            radioFor = nil
            return
        }

        if radioFor != hole, !making {   // (half a second's work: elsewhere)
            let dev = dev

            radio = nil
            radioGas = nil
            radioFor = hole
            making = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let made = RadioGas(dev: dev, spin: hole.x, charge: hole.y)

                DispatchQueue.main.async {
                    self?.making = false
                    if self?.radioFor == hole { self?.radio = made }
                }
            }
        }
        guard let radio else { return }

        if speed > 0, !radio.tick(budget: 0.0075, dt: dt, speed: speed) {   // (went bad: from the saved state again)
            radioFor = nil
            return
        }

        let e = cb.makeComputeCommandEncoder()!

        radio.show(e)
        e.endEncoding()
        radioGas = (radio.views, radio.how(ne0: settings.simNe0, rHigh: settings.simRHigh, rLow: settings.simRLow))
    }

    /// The disc's density at this moment. Goes before everything that looks at the gas.
    func bake(_ cb: MTLCommandBuffer, _ u: Uniforms) {
        if settings.hot && (radioGas != nil || awaitsRadio) {   // (the simulated flow is looked at instead: the maps' memory is given back)
            if gas.width > 8 { releaseMaps() }
            return
        }

        let away = length(D4(u.C)) / settings.edge   // (C's last component is 0)
        if away > 1.65 { far = true } else if away < 1.5 { far = false }   // from afar there is time for a finer map, and the whole disc is in view

        let size = Renderer.gasMaps[min(preferences.gas + (far ? 1 : 0), Renderer.gasMaps.count - 1)]
        let fmt: MTLPixelFormat = settings.fieldLines && settings.magnet > 0 ? .rg16Float : .r16Float   // (the second channel only for markers: every ray reads this map)
        if gas.width != size.0 || gas.pixelFormat != fmt { gas = Renderer.gasTexture(dev, size, format: fmt) }

        var level: UInt32 = gas.width > 1024 ? 2 : gas.width > 512 ? 1 : 0   // the light needs no more detail than that
        let lw = gas.width >> level
        if light.width != lw { light = Renderer.gasTexture(dev, (lw, gas.height >> level, gas.depth >> level), mips: 1, format: .r16Float) }

        // nothing to do if the gas hasn't moved: the disc is frozen, and neither the map nor the settings have changed
        var u = u

        // the gas in a command buffer of its own (committed first, so it runs first): its GPU time is measured, for the budget
        let fcb = queue.makeCommandBuffer()!
        let moved = flow.step(fcb, to: Double(u.film.w), disc, flowPSO, shift: stage["shiftFlow"]!, noise: flowNoise, rate: stage["flowRate"]!)

        fcb.commit()
        var deepMoved = false

        if settings.deep {
            // (the radio view's hot flow takes the thick ring, the thin disc the thin one: switching makes the other afresh)
            if deep == nil || !(deep!.t.isFinite) || deep!.thick != settings.hot {
                deep = MHDDisc.forApp(dev: dev, thick: settings.hot)
                deep?.loadState()
                deepMap = nil
            }

            if let deep {
                if deepMap == nil {
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: deep.n.0, height: deep.n.1 * 4, mipmapped: false)

                    d.usage = [.shaderRead, .shaderWrite]
                    d.storageMode = .private
                    deepMap = dev.makeTexture(descriptor: d)

                    // (lower half, upper half)
                    d.pixelFormat = .rgba16Float
                    d.width = 2 * deep.n.0
                    deepField = dev.makeTexture(descriptor: d)
                }
                if deep.warm { deep.saveState() }   // (once, past the warm-up: the next start begins from here)

                deepMoved = deep.tick(budget: deep.warm ? 0.004 : 0.008, map: deepMap, fieldMap: deepField)   // (twice while the turbulence grows: ~25 s rather than ~50)
            }
        } else if deep != nil { deep = nil }

        var same: [UInt8] = moved || deepMoved ? [1] : []

        same += withUnsafeBytes(of: &u.gen) { g in withUnsafeBytes(of: &u.fine) { f in Array(g) + Array(f) } }
        same += withUnsafeBytes(of: (gas.width, gas.height, gas.depth)) { Array($0) }
        if same == baked.0 && baked.1 === stage["bakeGas"] { return }

        // A big map, made every other frame: the gas turns with its orbit between, which the rays allow for (u.stale); what else changes
        // in a frame, the clumps' slow growth and decay, is a fraction of a per cent of their lives
        let shape = withUnsafeBytes(of: (gas.width, gas.height, gas.depth, settings)) { Array($0) }

        if Renderer.reuse && gas.width >= 1024 && !reused && shape == bakedShape && abs(u.film.w - mapTime) < 2 {
            reused = true
            return
        }

        reused = false
        bakedShape = shape
        mapTime = u.film.w
        baked = (same, stage["bakeGas"])

        let e = cb.makeComputeCommandEncoder()!

        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setTexture(noise, index: 0)

        var cells = SIMD3(UInt32(gas.width), UInt32(gas.height), UInt32(gas.depth))

        e.setComputePipelineState(stage["bakeRings"]!)
        e.setBuffer(rings, offset: 0, index: 1)
        e.setBytes(&cells, length: 16, index: 2)
        e.dispatchThreads(MTLSize(width: gas.width, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))

        var fp = flow.params(disc)

        e.setComputePipelineState(stage["flowMeans"]!)
        e.setTexture(flow.now, index: 0)
        e.setBuffer(flowRows, offset: 0, index: 0)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 1)
        e.dispatchThreads(MTLSize(width: FlowGrid.H, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        e.setBuffer(rings, offset: 0, index: 1)
        e.setTexture(noise, index: 0)
        e.setBuffer(flowRows, offset: 0, index: 4)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)   // (flowMeans had its rings there)
        e.setComputePipelineState(stage["bakeSwell"]!)
        e.setTexture(swell, index: 1)
        e.setTexture(flow.now, index: 3)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 3)
        e.dispatchThreads(MTLSize(width: swell.width, height: swell.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))   // (after the rings' means: it reads them)
        e.setComputePipelineState(stage["bakeGas"]!)
        e.setTexture(swell, index: 2)
        e.setTexture(flow.now, index: 3)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 3)
        e.setTexture(settings.deep ? deepMap ?? swell : swell, index: 5)   // (unread without DEEP)
        e.setTexture(gas, index: 1)

        if gas.pixelFormat == .rg16Float {   // the field lines, flat: made first, for bakeGas to copy into each height
            if markMap?.width != gas.width || markMap?.height != gas.height {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: gas.width, height: gas.height, mipmapped: false)

                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                markMap = dev.makeTexture(descriptor: d)
            }

            e.setTexture(markMap, index: 4)
            e.setComputePipelineState(stage["bakeMarks"]!)
            e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
            e.setComputePipelineState(stage["bakeGas"]!)
        } else { e.setTexture(markMap ?? gas, index: 4) }   // (unread)

        if Renderer.columns {
            e.setComputePipelineState(stage["bakeGasCol"]!)
            e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        else { e.dispatchThreads(MTLSize(width: gas.width, height: gas.height, depth: gas.depth), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4)) }

        e.endEncoding()

        let b = cb.makeBlitCommandEncoder()!

        b.generateMipmaps(for: gas)
        b.endEncoding()

        let l = cb.makeComputeCommandEncoder()!

        l.setComputePipelineState(stage["bakeLight"]!)
        l.setBytes(&level, length: 4, index: 1)
        l.setTexture(gas, index: 0)
        l.setTexture(light, index: 1)
        l.setTexture(swell, index: 2)

        let n = light.depth / 2, rows = min(8, max(1, 64 / n))   // (a thread a height, a few rows of them a group: see bakeLight)

        l.dispatchThreadgroups(MTLSize(width: (light.height + rows - 1) / rows, height: 2, depth: 1), threadsPerThreadgroup: MTLSize(width: n, height: rows, depth: 1))
        l.endEncoding()
    }

    /// Returns where, once the GPU is done, the number of overflow pieces the rays so far asked for will be (room or not).
    /// half: 0, or (the hot flow's) 1 + which half of a checkerboard of pixels to trace, the others kept as they are
    @discardableResult func trace(_ cb: MTLCommandBuffer, _ u: Uniforms, into c: RayCache, rows: Range<Int>, half: Int = 0) -> MTLBuffer {
        var u = u
        u.size = SIMD4(UInt32(c.w), UInt32(c.h), UInt32(rows.lowerBound), UInt32(half))

        if rows.lowerBound == 0 {
            let b = cb.makeBlitCommandEncoder()!

            b.fill(buffer: c.used, range: 0..<4, value: 0)
            b.endEncoding()
        }

        var room = c.room
        let e = cb.makeComputeCommandEncoder()!

        e.setComputePipelineState(stage[settings.hot ? radioGas == nil ? "traceHot" : "traceGas" : "traceRays"]!)

        // (the 3-D gas's maps: read only with DEEP)
        e.setTexture(deepOrBlank, index: 6)
        e.setTexture(deepFieldOrBlank, index: 7)
        e.setTexture(swell, index: 8)   // (the disc's own thickness: swellAt)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        if c.dirs == nil { c.dirs = dev.makeBuffer(length: c.capacity * 16, options: .storageModePrivate)! }

        e.setBuffer(c.recs, offset: 0, index: 1)
        e.setBuffer(c.dirs, offset: 0, index: 2)
        e.setBuffer(radial, offset: 0, index: 3)
        e.setBuffer(colour, offset: 0, index: 4)
        e.setBuffer(c.pool, offset: 0, index: 5)
        e.setBuffer(c.used, offset: 0, index: 6)
        e.setBytes(&room, length: 4, index: 7)
        e.setTexture(gas, index: 0)
        e.setTexture(noise, index: 1)
        e.setTexture(light, index: 2)

        var fp = flow.params(disc)

        e.setTexture(flow.now, index: 3)
        e.setBytes(&fp, length: MemoryLayout<FlowParams>.stride, index: 8)
        e.setBuffer(flowRows, offset: 0, index: 9)

        if settings.hot, var g = radioGas {
            e.setTexture(g.views[0], index: 1)
            e.setTexture(g.views[1], index: 2)
            e.setBytes(&g.how, length: MemoryLayout<GRMHD.Shown>.stride, index: 8)
        }

        e.dispatchThreads(MTLSize(width: half > 0 ? (c.w + 1) / 2 : c.w, height: rows.count, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.endEncoding()

        let wanted = dev.makeBuffer(length: 4, options: .storageModeShared)!
        let b = cb.makeBlitCommandEncoder()!

        b.copy(from: c.used, sourceOffset: 0, to: wanted, destinationOffset: 0, size: 4)
        b.endEncoding()

        return wanted
    }

    /// Lights the records and puts the picture on screen. Returns where the exposure reading will be once the GPU is done.
    func shade(_ cb: MTLCommandBuffer, _ u: Uniforms, _ c: RayCache, canvas: (Int, Int), samples: Double, newSky: Bool, to pass: MTLRenderPassDescriptor) -> MTLBuffer {
        if image?.width != canvas.0 || image?.height != canvas.1 {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: canvas.0, height: canvas.1, mipmapped: false)

            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            hdr = dev.makeTexture(descriptor: d)
            fresh = dev.makeTexture(descriptor: d)
            back = dev.makeTexture(descriptor: d)
            image = fresh   // (the finished picture goes where the gas's light was: that has been used up by then, and is made anew next frame)
        }

        var u = u

        u.size = SIMD4(UInt32(c.w), UInt32(c.h), 0, 0)
        u.film.y = Float(c.w) / u.film.y
        u.pace = SIMD4(UInt32(samples * 16), 0, 0, 0)   // (in sixteenths)

        let sums = dev.makeBuffer(length: Renderer.mapW * Renderer.mapH * 8, options: .storageModeShared)!
        let e = cb.makeComputeCommandEncoder()!

        func run(_ p: MTLComputePipelineState, _ w: Int, _ h: Int, _ t: [MTLTexture?]) {
            e.setComputePipelineState(p)
            for (i, x) in t.enumerated() { e.setTexture(x, index: i) }

            e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setBuffer(c.recs, offset: 0, index: 1)
        e.setBuffer(c.dirs, offset: 0, index: 2)
        e.setBuffer(radial, offset: 0, index: 3)
        e.setBuffer(colour, offset: 0, index: 4)
        e.setBuffer(c.pool, offset: 0, index: 5)
        e.setTexture(deepOrBlank, index: 6)
        e.setTexture(swell, index: 8)
        run(stage["shade"]!, c.w, c.h, [gas, fresh, fine, light])

        if newSky {
            e.setBuffer(starlight, offset: 0, index: 4)
            e.setBuffer(skyParams, offset: 0, index: 6)
            run(stage["backdrop"]!, c.w, c.h, [galaxy, back, stars])
        }

        run(stage["resolve"]!, c.w, c.h, [fresh, back, hdr])
        if !apples.isEmpty && !settings.hot { drawApples(e, u, c, run) }

        e.setBuffer(sums, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        run(stage["reduce"]!, Renderer.mapW, Renderer.mapH, [hdr, small])
        run(stage["haloMap"]!, Renderer.mapW, Renderer.mapH, [small, halo])

        if settings.flare > 0 {
            run(stage["streakIn"]!, smear.width, smear.height, [hdr, bright])
            run(stage["streak"]!, smear.width, smear.height, [bright, smear])
        }

        var beam = spreadByBeam(u, run, e)

        e.setBytes(&beam, length: MemoryLayout<Beam>.stride, index: 2)
        run(stage["tone"]!, c.w, c.h, [hdr, halo, image, smear, beam.cell > 0 ? beamMaps[0] : small])
        e.endEncoding()

        let r = cb.makeRenderCommandEncoder(descriptor: pass)!
        var used = SIMD2<Float>(Float(c.w), Float(c.h))

        r.setRenderPipelineState(presentPSO)
        r.setFragmentTexture(image, index: 0)
        r.setFragmentBytes(&used, length: 8, index: 0)
        frame += 1

        var film = SIMD4(Float(settings.grain35), Float(frame % 4096 * 3), Float(bars), Float(c.w) / Float(c.h))

        r.setFragmentBytes(&film, length: 16, index: 1)
        r.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        r.endEncoding()
        return sums
    }

    // ── the telescope's beam (11-beam.metal) ──
    struct Beam {
        var cell: UInt32 = 0, sigma: Float = 0, w: UInt32 = 0, h: UInt32 = 0, keep: UInt32 = 0
    }

    /// The last radio picture as the beam leaves it: Stokes I in cells, once the GPU is done, and how many M one is across. Kept only when
    /// a ring is to be fitted to it: with a narrow beam it is as big as the picture
    struct Spread {
        let map: MTLBuffer, w: Int, h: Int, cell: Double
    }

    private(set) var spread: Spread?
    private var beamMaps: [MTLTexture] = []

    private func spreadByBeam(_ u: Uniforms, _ run: (MTLComputePipelineState, Int, Int, [MTLTexture?]) -> Void, _ e: MTLComputeCommandEncoder) -> Beam {
        let W = Int(u.size.x), H = Int(u.size.y), C = SIMD3(Double(u.C.x), Double(u.C.y), Double(u.C.z))
        let pixel = 2 * Double(u.view.x) / Double(W) * length(C), sigma = settings.beam / 2.354_82 / pixel   // (M a pixel; pixels)

        guard settings.hot, sigma > 0.3 else {
            spread = nil
            ring = nil
            beamMaps = []
            return Beam()
        }

        // the cells' averaging and the spline spread by (n² − 1)/12 and n²/3 pixels² themselves
        let n = max(1, Int(sigma / 4)), N = Double(n), w = (W + n - 1) / n, h = (H + n - 1) / n
        let left = n == 1 ? sigma * sigma : sigma * sigma - (N * N - 1) / 12 - N * N / 3
        var beam = Beam(cell: UInt32(n), sigma: Float(sqrt(left) / N), w: UInt32(w), h: UInt32(h), keep: fitDue ? 1 : 0)

        if beamMaps.isEmpty || beamMaps[0].width < w || beamMaps[0].height < h || beamMaps[0].width > 2 * w {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w + w / 8, height: h + h / 8, mipmapped: false)

            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            beamMaps = [dev.makeTexture(descriptor: d)!, dev.makeTexture(descriptor: d)!]
        }

        let map = fitDue ? dev.makeBuffer(length: w * h * 4, options: .storageModeShared)! : nil

        e.setBytes(&beam, length: MemoryLayout<Beam>.stride, index: 2)
        e.setBuffer(map ?? colour, offset: 0, index: 4)   // (unread without `keep`)
        run(stage["beamIn"]!, w, h, [hdr, beamMaps[0]])

        for pass in 0..<2 {
            var way = SIMD2<UInt32>(pass == 0 ? 1 : 0, pass == 0 ? 0 : 1)

            e.setBytes(&way, length: 8, index: 3)
            run(stage["beamSpread"]!, w, h, [beamMaps[pass], beamMaps[1 - pass]])
        }

        spread = map.map { Spread(map: $0, w: w, h: h, cell: pixel * N) }
        return beam
    }

    /// The ring in that picture, as the EHT measures it, lengths in M: fitted off the main thread, one at a time, two seconds apart (each takes some tenths of one)
    private(set) var ring: Crescent.Fit?
    private var fitting = false, fitted = 0.0
    private var fitDue: Bool { !isWallpaper && !fitting && ProcessInfo.processInfo.systemUptime - fitted > 2 }   // (the wallpaper shows no readouts)

    func noteRing(_ s: Spread) {
        guard fitDue else { return }

        fitting = true

        let beam = settings.beam

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let f = Renderer.fitRing(s, beam: beam)

            DispatchQueue.main.async {
                self?.fitting = false
                self?.fitted = ProcessInfo.processInfo.systemUptime
                self?.ring = f
            }
        }
    }

    /// The crescent, looked for where the light is and at about the size of a hole's shadow (2√27 M), or nil if there is none to speak of
    static func fitRing(_ s: Spread, beam: Double) -> Crescent.Fit? {
        let p = s.map.contents().bindMemory(to: Float.self, capacity: s.w * s.h), shadow = 2 * 27.0.squareRoot(), n = min(s.w, s.h, Int(3.2 * shadow / s.cell))
        guard n > 8, beam < shadow else { return nil }

        var top: Float = 0, x = 0.0, y = 0.0, sum = 0.0
        for i in 0..<s.w * s.h where p[i].isFinite { top = max(top, p[i]) }

        for j in 0..<s.h { for i in 0..<s.w where p[j * s.w + i] > 0.3 * top {
            let v = Double(p[j * s.w + i])
            x += v * Double(i)
            y += v * Double(j)
            sum += v
        } }

        guard sum > 0 else { return nil }

        let x0 = min(max(Int(x / sum) - n / 2, 0), s.w - n), y0 = min(max(Int(y / sum) - n / 2, 0), s.h - n)
        var square = [Double]()

        for j in (y0..<y0 + n).reversed() { for i in x0..<x0 + n { square.append(Double(p[j * s.w + i])) } }   // (y up)

        guard let f = Crescent.fit(square, width: n, pixel: s.cell, beam: beam, guess: shadow), f.residual < 0.06, f.diameter > 0.5 * shadow, f.diameter < 2 * shadow else { return nil }
        return f
    }

    // ── the apples (Apple.swift) ──
    private(set) var apples: [Apple] = []
    var appleTime = 0.0                        // their clock, M
    private var applesLit = false              // whether the disc's light on them is up to date
    private var appleLit: MTLBuffer?, appleTiles: MTLBuffer?, appleStrain: MTLBuffer?
    static let allTiles = CommandLine.arguments.contains("--alltiles")   // (look for them in every pixel: to check that the tiles miss none)

    /// Lets go of one from where the viewer is, once its stages are there (a moment, the first time). Not in the radio view, where it would show as nothing
    func drop(_ f: @escaping () -> Flight, wait: Bool = false) {
        guard !settings.hot else { return }

        func go() {
            guard let a = Apple(f(), at: appleTime) else { return }
            if apples.count >= Apple.most { apples.removeFirst() }

            apples.append(a)
            applesLit = false
        }

        if stage["apples"] != nil {
            go()
            return
        }
        guard !ripening else { return }

        ripening = true
        let l = lib, c = constants

        func make() -> [String: MTLComputePipelineState]? {
            do {
                return try Renderer.specialise(l, c, Renderer.appleKernels)
            } catch {
                fputs("No apple: \(error)\n", stderr)
                return nil
            }
        }

        func ready(_ st: [String: MTLComputePipelineState]?) {
            ripening = false
            guard let st else { return }

            if c == constants {   // (the settings changed meanwhile: again, for the new ones)
                stage.merge(st) { $1 }
                go()
            } else {
                drop(f)
            }
        }

        if wait {
            ready(make())
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                let st = make()
                DispatchQueue.main.async { ready(st) }
            }
        }
    }

    private var ripening = false

    func clearApples() {
        apples = []
        appleLit = nil
        appleTiles = nil
        appleStrain = nil
    }

    private func drawApples(_ e: MTLComputeCommandEncoder, _ u: Uniforms, _ c: RayCache, _ run: (MTLComputePipelineState, Int, Int, [MTLTexture?]) -> Void) {
        let from = Double(length(SIMD3(u.C.x, u.C.y, u.C.z)))
        apples.removeAll { $0.gone(at: appleTime, from: from) }

        guard !apples.isEmpty else {
            clearApples()
            return
        }
        guard stage["apples"] != nil else { return }

        let one = MemoryLayout<Apple.Entry>.stride

        if !applesLit || appleLit == nil {
            let m = apples.flatMap { $0.moments() }
            if appleLit == nil { appleLit = dev.makeBuffer(length: Apple.most * Apple.knots * 6 * 16, options: .storageModePrivate) }

            e.setBuffer(dev.makeBuffer(bytes: m, length: m.count * one, options: .storageModeShared), offset: 0, index: 0)
            e.setBuffer(appleLit, offset: 0, index: 1)
            e.setBuffer(colour, offset: 0, index: 4)
            e.setComputePipelineState(stage["appleLight"]!)
            e.dispatchThreads(MTLSize(width: m.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            applesLit = true

            // how each comes apart (nothing is read for one that doesn't)
            let room = AppleStrain.knots * AppleStrain.row, whole = [SIMD4<Float>](repeating: .zero, count: room)
            let strain = apples.contains { $0.strain != nil } ? apples.flatMap { $0.strain?.table ?? whole } : [.zero]
            appleStrain = dev.makeBuffer(bytes: strain, length: strain.count * 16, options: .storageModeShared)
        }

        // the part of each fall whose light could be arriving now
        var table: [Apple.Entry] = [], info: [Apple.Info] = [], n = Int32(apples.count), u = u

        for a in apples {
            let back = min(max(appleTime - a.born, 1e-3), 2.5 * (from + a.top) + 150)

            table += a.table(now: appleTime, back: back, az: Double(u.view.w))
            info.append(a.info(now: appleTime, back: back))
        }

        let tw = (c.w + 7) / 8, th = (c.h + 7) / 8
        if (appleTiles?.length ?? 0) < tw * th { appleTiles = dev.makeBuffer(length: tw * th, options: Renderer.allTiles ? .storageModeShared : .storageModePrivate) }

        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setBuffer(c.recs, offset: 0, index: 1)
        e.setBuffer(colour, offset: 0, index: 4)
        e.setBuffer(appleTiles, offset: 0, index: 7)
        e.setBytes(info, length: info.count * MemoryLayout<Apple.Info>.stride, index: 8)
        e.setBuffer(dev.makeBuffer(bytes: table, length: table.count * one, options: .storageModeShared), offset: 0, index: 9)
        e.setBuffer(appleLit, offset: 0, index: 10)
        e.setBytes(&n, length: 4, index: 11)
        e.setBuffer(appleStrain, offset: 0, index: 12)
        if Renderer.allTiles { memset(appleTiles!.contents(), 1, tw * th) } else { run(stage["appleTiles"]!, tw, th, []) }

        run(stage["apples"]!, c.w, c.h, [gas, hdr, fine, light, back])
    }

    /// Lets go of the picture's textures and the gas map (made again, at the size wanted, by the next frame)
    func releaseCanvas() {
        image = nil
        hdr = nil
        fresh = nil
        back = nil
        radio = nil
        radioGas = nil
        radioFor = nil
        releaseMaps()
    }

    private func releaseMaps() {
        gas = Renderer.gasTexture(dev, (8, 8, 8), mips: 1)
        light = gas
        baked = ([], nil)
    }

    /// brightness-weighted mean brightness of the gas, raised by how much of the frame it lights up
    // the radio view's 230 GHz flux, from the mean brightness temperature over the picture (reduce's sums, in the radio view T_b),
    // for the readout: meanTb (10⁹ K) and the picture's height over width
    var meanTb = 0.0, radioAspect = 1.0

    func noteRadio(_ b: MTLBuffer) {
        let n = Renderer.mapW * Renderer.mapH, p = b.contents().bindMemory(to: SIMD2<Float>.self, capacity: n)
        var s = 0.0
        for i in 0..<n { s += Double(p[i].x) }
        if s.isFinite { meanTb = s / Double(n) }
        if let h = hdr { radioAspect = Double(h.height) / Double(h.width) }
    }

    func reading(_ b: MTLBuffer) -> Double {
        let n = Renderer.mapW * Renderer.mapH, p = b.contents().bindMemory(to: SIMD2<Float>.self, capacity: n)
        var s = D2()
        for i in 0..<n { s += D2(p[i]) }

        s /= Double(n)
        return s.y > 1e-7 ? s.x / s.y + 4 * s.y : 0
    }
}
