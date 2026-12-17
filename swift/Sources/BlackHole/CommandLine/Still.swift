// `--render out.png`: one picture, rendered offscreen and saved as a PNG, with the checks and measurements that can be asked of it.
// The steps run in the order of `run()`; each option is documented where it is read.
import AppKit
import Metal
import simd
import KerrPhysics

final class Still {
    private let path: String
    private let size: [Int]                  // the PNG's width and height
    private let width: Int, height: Int      // what is rendered: the size times --ss, scaled down when saved
    private var flight: Flight
    private let windTest = arguments.contains("--windtest")
    private var camera = Cam(), uniforms = Uniforms()
    private var cache: RayCache!, target: MTLTexture!
    private var radioGasMid = 0.0   // a loaded simulated gas's density in the midplane at 5 M
    private var traceMs = 1e9, shadeMs = 1e9, bakeMs = 1e9

    init(path: String, start: StartView) {
        self.path = path
        preferences.gas = min(max(Int(number("--gas", Double(preferences.gas))), 0), 3)

        let size = (option("--size") ?? "3024x1964").split(separator: "x").compactMap { Int($0) }
        guard size.count == 2, size[0] > 0, size[1] > 0 else { fail("--size wants WIDTHxHEIGHT") }

        let supersample = max(1, Int(number("--ss", 2)))

        self.size = size
        width = size[0] * supersample
        height = size[1] * supersample
        guard max(width, height) <= 16384 else { fail("too big: size × ss must stay within 16384") }

        flight = start.wallpaper?.flight ?? Flight(dist: number("--dist", Tuning.startDistance), tilt: number("--tilt", Tuning.startTilt))
        if let f = start.preset, option("--dist") == nil { flight = f }   // (--dist, --tilt: a preset seen from elsewhere)
    }

    func run() -> Never {
        placeCamera()
        if windTest { seedWindingTest() }

        applyGasOptions()
        startDeepGas()
        loadRadioGas()
        evolveGas()
        dropApples()
        draw()
        fitRadioGas()
        printLightCurve()
        printFlowStatistics()
        printStepRates()
        benchmarkRadioGas()
        benchmarkShading()
        printRadioFlux()
        printHotFlowSpectrum()
        printPolarisation()
        checkRing()
        measureBeam()
        printSummary()
        save()
    }

    /// Where the camera is: --fall, --slingshot, --yaw, --pitch, --speed
    private func placeCamera() {
        let fall = number("--fall", 0)

        if fall > 0 {
            var k = Input()
            k.fall = true
            for _ in 0..<Int(fall * 60) { flight.step(1 / 60, k, renderer.disc) }
        }
        if let seconds = option("--slingpath").flatMap(Double.init) { printSlingshotPath(seconds) }

        let sling = number("--slingshot", 0)

        if sling > 0 {
            flight = Flight.slingshot(renderer.disc)
            for _ in 0..<Int(sling * 60) { flight.step(1 / 60, Input(), renderer.disc) }

            renderer.bars = 1
        }

        // (turned from where the camera looks by itself, radians)
        flight.yaw += number("--yaw", 0)
        flight.pitch += number("--pitch", 0)
        if flight.mode == .free { flight.beta = number("--speed", 0) * D3(cos(flight.pitch) * cos(flight.yaw), cos(flight.pitch) * sin(flight.yaw), sin(flight.pitch)) }
    }

    /// --slingpath seconds: where the slingshot goes, each second (r, height, crossing the plane); then stops
    private func printSlingshotPath(_ seconds: Double) -> Never {
        var f = Flight.slingshot(renderer.disc), lastZ = f.P.z
        print(String(format: "start r %.0f  z %.0f  edge %.0f", rKS(f.P), f.P.z, settings.edge))

        let fps = number("--fps", 60), every = Int(fps.rounded())
        var rMin = 1e9

        for i in 1...Int(seconds * fps) {
            f.step(1 / fps, Input(), renderer.disc)
            rMin = min(rMin, rKS(f.P))

            if f.mode == .free {
                print(String(format: "%.1f s: out at r %.0f, handed over (closest %.2f M)", Double(i) / fps, length(f.P), rMin))
                break
            }
            if (f.P.z > 0) != (lastZ > 0) { print(String(format: "%.2f s: crosses the plane at r %.1f", Double(i) / fps, rKS(f.P))) }

            lastZ = f.P.z
            if i % every == 0 { print(String(format: "%.0f s: r %.1f  z %.1f", Double(i) / fps, rKS(f.P), f.P.z)) }
        }

        exit(0)
    }

    /// --windtest: a weak field, A = ε cos 2φ (purely radial, B_φ = 0), wound up by the shear with nothing else going on: no dynamo,
    /// stirring, viscosity or resistivity. Frozen in, A(r, φ, t) = A₀(φ − Ω(r) t) exactly, so rms B_φ / rms B_r = |r dΩ/dr| t.
    private func seedWindingTest() {
        settings.magnet = -1
        settings.stir = 0
        settings.alpha = 0
        settings.resist = 0

        let f = renderer.flow, Wf = FlowGrid.W, Hf = FlowGrid.H

        f.seed(renderer.disc)
        f.dirty = false
        f.debt = 0

        var px = [Float](repeating: 0, count: Wf * Hf * 4)
        f.now.getBytes(&px, bytesPerRow: Wf * 16, from: MTLRegionMake2D(0, 0, Wf, Hf), mipmapLevel: 0)
        for j in 0..<Hf { for i in 0..<Wf { px[(j * Wf + i) * 4 + 3] = Float(1e-6 * cos(2 * 2 * Double.pi * (Double(i) + 0.5) / Double(Wf))) } }

        f.now.replace(region: MTLRegionMake2D(0, 0, Wf, Hf), mipmapLevel: 0, withBytes: px, bytesPerRow: Wf * 16)
    }

    /// --bump amp,r0,w: a ring of extra density (FlowGrid.bump); --quiet: nothing put into the flow but 10⁻³ noise at the start (no
    /// stirring, no field loops), so whatever eddies there are, it made; --untiled: the flow's plain step, not its tiled one
    private func applyGasOptions() {
        if let b = option("--bump")?.split(separator: ",").compactMap({ Double($0) }), b.count == 3 {
            FlowGrid.bump = (b[0], b[1], b[2])
            renderer.flow.dirty = true
        }

        if arguments.contains("--quiet") {
            settings.stir = 0
            settings.magnet = settings.magnet > 0 ? -1 : 0
            FlowGrid.seedNoise = 1e-3
            renderer.flow.dirty = true
        }
        if arguments.contains("--untiled") { Renderer.tiled = false }
    }

    /// --deep N: the 3-D gas, N orbits at r = 10 M before the picture (4 by default: turbulent by 2–3)
    private func startDeepGas() {
        guard settings.deep else { return }

        if let disc = MHDDisc.forApp(dev: renderer.dev, thick: settings.hot) {
            // (from the warmed-up ring the app keeps, if there is one: the same ring, from the same seed, so only the moment of its
            // turbulence differs; 14 s of a still's start-up was the ring's first 4 orbits. Saved once past its warm-up if not)
            let orbits = number("--deep", 4), t0 = Date(), target = orbits * 2 * Double.pi / MHDDisc.omega(10)
            disc.loadState()
            if disc.t < target { disc.advance(by: target - disc.t) }
            if disc.warm { disc.saveState() }

            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: disc.n.0, height: disc.n.1 * 4, mipmapped: false)

            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            renderer.deepMap = renderer.dev.makeTexture(descriptor: d)
            d.pixelFormat = .rgba16Float
            d.width = 2 * disc.n.0
            renderer.deepField = renderer.dev.makeTexture(descriptor: d)
            disc.tick(budget: 0, map: renderer.deepMap, fieldMap: renderer.deepField)
            while disc.inFlight { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }

            disc.inFlight = true   // (held: the picture keeps this map, no more steps)
            renderer.deep = disc
            print(String(format: "3-D gas: %.0f orbits at r = 10 in %.1f s", orbits, Date().timeIntervalSince(t0)))
        }
    }

    /// --radiogas FILE: the radio view through a saved simulated gas (GRMHD); --gasdensity: g cm⁻³ per unit of its density
    /// A saved wallpaper (--wall, --wallid) that has its gas simulated: as it starts out in the window
    private func loadRadioGas() {
        guard let f = option("--radiogas") else {
            if start.wallpaper != nil, renderer.simulatesRadio, let g = RadioGas(dev: renderer.dev, spin: settings.spin, charge: settings.charge) {
                let cb = renderer.queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!

                g.show(e)
                e.endEncoding()
                cb.commit()
                renderer.radioGas = (g.views, g.how(ne0: settings.simNe0, rHigh: settings.simRHigh, rLow: settings.simRLow))
            }
            return
        }
        guard settings.hot else { return }
        guard let g = f == "formulas" ? GRMHD.formulas(renderer.dev, settings) : GRMHD.load(URL(fileURLWithPath: f), dev: renderer.dev) else { fail("can't read the gas in \(f)") }

        guard abs(g.a - settings.spin) < 2e-3, abs(g.q - settings.charge) < 2e-3 else { fail("the gas in \(f) is round a hole of spin \(g.a), not \(settings.spin): say --spin \(g.a)") }

        var how = g.shown
        how.density = Float(number("--gasdensity", 1e-17))
        how.polarity = Float(number("--gaspolarity", 1))
        how.rHigh = Float(f == "formulas" ? settings.rHigh : settings.simRHigh)
        how.rLow = Float(f == "formulas" ? 1 : settings.simRLow)
        how.step = Float(number("--gasstep", 0.022))
        how.rMax = Float(number("--gasrmax", 40))

        let views = g.makeViews(), cb = renderer.queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!

        g.show(e, from: g.prim, to: g.prim, 1, into: views)
        e.endEncoding()
        cb.commit()
        renderer.radioGas = (views, how)
        radioGasMid = g.midDensity(5)
    }

    /// --fitflux JY: the simulated gas's density that gives this flux. The gas's own equations don't fix it: the EHT sets it the same way
    private func fitRadioGas() {
        let want = number("--fitflux", 0)
        guard want > 0, renderer.radioGas != nil else { return }

        for _ in 0..<12 {
            guard let f = radioFlux(), f.jy > 0, abs(f.jy / want - 1) > 0.005 else { break }

            renderer.radioGas!.how.density *= Float(min(max(pow(want / f.jy, 0.6), 0.1), 10))
            draw()
        }
        // (as the app has it: the electrons at 1 M, by n ∝ r^−1.1 from the gas's midplane at 5 M)
        print(String(format: "gas density %.4g g cm⁻³ a unit: simulated n_e0 %.4g", renderer.radioGas!.how.density, Double(renderer.radioGas!.how.density) / Synchrotron.mp * radioGasMid * pow(5, 1.1)))
    }

    /// --evolve M: how long the gas has flowed before the picture (12 M by default, enough to stir it up), in GPU-sized chunks
    private func evolveGas() {
        let want = max(12, number("--evolve", 12)), pso = renderer.flowPSO, every = number("--vortices", 0), often = number("--track", 0)   // --track M: follow the eddies, a census every M
        var next = every, nextTrack = often
        let tracker = VortexTracker()
        let t0 = Date()

        while renderer.flow.time < want - 1e-6 {
            renderer.flow.debt = min(want - renderer.flow.time, every > 0 ? min(4, next - renderer.flow.time) : 4, often > 0 ? nextTrack - renderer.flow.time : 20)
            let cb = renderer.queue.makeCommandBuffer()!

            let moved = renderer.flow.step(cb, to: 0, renderer.disc, pso, shift: renderer.shiftPSO, noise: renderer.flowNoise, rate: arguments.contains("--boundstep") ? nil : renderer.ratePSO)
            renderer.measureFlow(cb)
            cb.commit()
            cb.waitUntilCompleted()
            renderer.noteInflow()
            if !moved { break }   // (its effect on the clouds is set to 0: it stands still, and its clock with it)

            if often > 0 && renderer.flow.time >= nextTrack - 1e-6 {
                let ff = FlowField(renderer.flow, renderer.disc)

                tracker.update(ff, ff.census(), time: renderer.flow.time)
                nextTrack += often
            }

            if every > 0 && renderer.flow.time >= next - 1e-6 {   // --vortices M: the eddy census every M
                let ff = FlowField(renderer.flow, renderer.disc)

                print(ff.report(time: renderer.flow.time))
                next += every
                if often > 0 { print(tracker.report()) }
                if let r0 = option("--modes").flatMap(Double.init) { print("   modes at r \(r0): " + ff.modes(at: r0).enumerated().map { String(format: "m%d %.2e", $0.offset + 1, $0.element) }.joined(separator: "  ")) }
            }
        }
        if every > 0 || arguments.contains("--flowbench") { print(String(format: "(%.0f M of flow in %.1f s: %d steps, %.3f GPU ms a step, mean dt %.4f M)", renderer.flow.time, Date().timeIntervalSince(t0), renderer.flow.steps, renderer.flow.gpuMs / Double(max(renderer.flow.steps, 1)), renderer.flow.time / Double(max(renderer.flow.steps, 1)))) }

        if arguments.contains("--inflow") {   // the gas reaching the hole, as it varied (what powers the corona's flicker)
            let m = renderer.inflowMean, xs = renderer.inflow.filter { $0.t > renderer.flow.time - 600 }.map { $0.mdot / max(m, 1e-30) }
            let rms = (xs.map { ($0 - 1) * ($0 - 1) }.reduce(0, +) / Double(max(xs.count, 1))).squareRoot()

            print(String(format: "inflow at the inner edge: mean %.3g, rms %.0f%% over the last 600 M (%d samples)", m, 100 * rms, xs.count))
            print("  every ~10 M:", stride(from: 0, to: xs.count, by: max(1, xs.count / 60)).map { String(format: "%.2f", xs[$0]) }.joined(separator: " "))
        }
        if arguments.contains("--profile") { print(FlowField(renderer.flow, renderer.disc).profile()) }
        if let m = option("--vortmap") { FlowField(renderer.flow, renderer.disc).map(m) }
    }

    /// --apple M: an apple let go from here M ago (in the chart's time), or several, M,M,…; --applefrom dist,tilt,φ: from there instead
    /// (φ round from here, radians: π is behind the hole); --alltiles: looked for in every pixel, to check that no image is missed
    private func dropApples() {
        guard let a = option("--apple") else { return }

        var from = flight

        if let v = option("--applefrom")?.split(separator: ",").compactMap({ Double($0) }), v.count == 3 {
            let az = v[2] + atan2(flight.P.y, flight.P.x)
            from = Flight(dist: v[0], tilt: v[1])
            let l = hypot(from.P.x, from.P.y)

            from.P = D3(l * cos(az), l * sin(az), from.P.z)
            from.yaw += az
        }

        for m in a.split(separator: ",").compactMap({ Double($0) }) {
            renderer.appleTime = -m
            renderer.drop({ from }, wait: true)

            if let x = renderer.apples.last {
                let e = x.errors()
                print(String(format: "apple: radius %.2f M, let go at r = %.2f M, %@; now %@   (path: %d steps, |u·u + 1| ≤ %.1e, axes ≤ %.1e)", x.size, rKS(x.path[0].x), x.crossed.map { String(format: "at the horizon after %.1f M (%.2f M of its own time)", $0 - x.born, x.path.first { rKS($0.x) < renderer.disc.RH * 1.02 }?.tau ?? 0) } ?? "never at the horizon", x.radius(at: 0).map { String(format: "r = %.2f M", $0) } ?? "past the end of its path", x.path.count, e.unit, e.axes))

                if let s = x.strain {
                    let at = x.path.first { $0.t >= s.broke }!, horizon = x.path.firstIndex { rKS($0.x) < renderer.disc.RH * 1.02 } ?? x.path.count - 1
                    let k = horizon * (AppleStrain.knots - 1) / (x.path.count - 1), row = s.table[k * AppleStrain.row]
                    print(String(format: "torn apart at r = %.2f M; at the horizon broken %d times over, reaching %.1f radii, drawn at %.2f of its size", rKS(at.x), Int(row.z), row.y, row.x))
                }
            }
        }

        renderer.appleTime = 0
    }

    /// Traces the rays and shades them: twice, as the first picture meters the exposure (--bench: many times, timed)
    private func draw() {
        camera = flight.camera()
        uniforms = renderer.uniforms(camera, time: number("--time", 0) * settings.speed, refWidth: number("--ref", Double(size[0])))
        cache = RayCache(renderer.dev, pixels: width * height)
        cache.w = width
        cache.h = height

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)

        d.usage = [.renderTarget]
        d.storageMode = .shared
        target = renderer.dev.makeTexture(descriptor: d)!

        if arguments.contains("--bench") {   // the disc's map is made every frame: time it at a few moments (the picture is of --time)
            for i in 1...6 {
                let cb = renderer.queue.makeCommandBuffer()!

                renderer.bake(cb, renderer.uniforms(camera, time: (number("--time", 0) + 0.37 * Double(i)) * settings.speed, refWidth: number("--ref", Double(size[0]))))
                cb.commit()
                cb.waitUntilCompleted()
                bakeMs = min(bakeMs, (cb.gpuEndTime - cb.gpuStartTime) * 1e3)
            }
        }

        for pass in 0..<(arguments.contains("--bench") ? 12 : 2) {   // (the first pass meters the exposure)
            var t = 0.0

            do {   // --stale M: the gas map made M of disc time earlier, as the app's every-other-frame maps are (to check the rays allow for it)
                let cb = renderer.queue.makeCommandBuffer()!, st = number("--stale", 0)

                if st > 0 {
                    renderer.bake(cb, renderer.uniforms(camera, time: number("--time", 0) * settings.speed - st, refWidth: number("--ref", Double(size[0]))))
                    uniforms.stale.x = Float(st)
                } else {
                    renderer.bake(cb, uniforms)
                }

                cb.commit()
                cb.waitUntilCompleted()
            }

            var wanted: MTLBuffer!

            repeat {
                t = 0

                for y in stride(from: 0, to: height, by: 1024) {   // in strips, so a huge still can't trip the GPU watchdog
                    let cb = renderer.queue.makeCommandBuffer()!

                    wanted = renderer.trace(cb, uniforms, into: cache, rows: y..<min(y + 1024, height))
                    cb.commit()
                    cb.waitUntilCompleted()
                    t += cb.gpuEndTime - cb.gpuStartTime
                }
                if pass == 0 && arguments.contains("--rooms") { print("overflow pieces wanted:", wanted.contents().load(as: UInt32.self), "room:", cache.room, "pixels:", width * height) }
            } while cache.grow(wanted.contents().load(as: UInt32.self))

            traceMs = min(traceMs, t * 1e3)
            let p = MTLRenderPassDescriptor(), frames = arguments.contains("--bench") ? 2 : 1

            p.colorAttachments[0].texture = target
            p.colorAttachments[0].loadAction = .dontCare
            p.colorAttachments[0].storeAction = .store

            var sums: MTLBuffer!, error: Error?
            for _ in 0..<frames {
                let cb = renderer.queue.makeCommandBuffer()!

                sums = renderer.shade(cb, uniforms, cache, canvas: (width, height), samples: number("--samples", 20), newSky: true, to: p)
                cb.commit()
                cb.waitUntilCompleted()
                shadeMs = min(shadeMs, (cb.gpuEndTime - cb.gpuStartTime) * 1e3)
                error = error ?? cb.error
            }
            if settings.hot { renderer.noteRadio(sums) }

            if pass == 0 {
                renderer.expose(renderer.reading(sums), dt: 0)
                uniforms = renderer.uniforms(camera, time: number("--time", 0) * settings.speed, refWidth: number("--ref", Double(size[0])))
            }

            if let e = error {
                fputs("GPU error: \(e)\n", stderr)
                exit(1)
            }
        }
    }

    // ── measurements of the finished picture ──
    /// The picture before its film look, as half floats, four a pixel (in the radio view: Stokes I as T_b in 10⁹ K, then Q and U)
    private func pixels(of h: MTLTexture) -> [Float16] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: h.pixelFormat, width: h.width, height: h.height, mipmapped: false)
        d.storageMode = .shared
        let s = renderer.dev.makeTexture(descriptor: d)!, cb = renderer.queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!

        b.copy(from: h, to: s)
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        var px = [Float16](repeating: 0, count: h.width * h.height * 4)

        s.getBytes(&px, bytesPerRow: h.width * 8, from: MTLRegionMake2D(0, 0, h.width, h.height), mipmapLevel: 0)
        return px
    }

    /// --lightcurve N,dt (with --deep, the radio view and --preset): the 230 GHz flux as the 3-D gas keeps evolving, N more pictures
    /// dt ring orbits (at R = 10) apart. The ring's time is the real one scaled by the radius mapping (R = 6 r/r_isco: t ∝ (r_isco/6)^1.5).
    /// M₃: σ/μ of the flux within windows of 530 M (3 h of Sgr A*), averaged (Wielgus et al. 2022; Sgr A* 2017: 0.03–0.05)
    private func printLightCurve() {
        guard let lc = option("--lightcurve")?.split(separator: ",").compactMap({ Double($0) }), lc.count == 2, settings.hot, let disc = renderer.deep,
           let n = option("--preset"), let src = Sources.all.first(where: { $0.name == n }) else { return }

        func flux() -> Double {
            let h = renderer.hdr!, px = pixels(of: h)
            var tb = 0.0

            for i in 0..<(h.width * h.height) {
                let v = Double(px[i * 4])
                if v.isFinite { tb += v }
            }

            let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12, pix = settings.fov * Double.pi / 180 * camera.dist / Double(h.width) * tg

            return 2 * 1.380_649e-16 * settings.nu * settings.nu / (2.997_924_58e10 * 2.997_924_58e10) * tb * 1e9 * pix * pix / 1e-23
        }

        // (real M per ring M: the Kerr orbit at the radius R = 10 is laid on, r = 10 r_isco/6, P = 2π(r^1.5 + a), over the ring's own there)
        let orbit = 2 * Double.pi / MHDDisc.omega(10), r10 = 10 * renderer.disc.RIN / 6, scale = 2 * Double.pi * (pow(r10, 1.5) + settings.spin) / orbit
        var ts = [0.0], fs = [flux()]

        for k in 1...Int(lc[0]) {
            disc.inFlight = false
            disc.advance(by: lc[1] * orbit)
            disc.tick(budget: 0, map: renderer.deepMap, fieldMap: renderer.deepField)
            while disc.inFlight { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }

            disc.inFlight = true
            let cb = renderer.queue.makeCommandBuffer()!

            renderer.bake(cb, uniforms)
            cb.commit()
            cb.waitUntilCompleted()

            for y in stride(from: 0, to: height, by: 1024) {
                let cb = renderer.queue.makeCommandBuffer()!

                _ = renderer.trace(cb, uniforms, into: cache, rows: y..<min(y + 1024, height))
                cb.commit()
                cb.waitUntilCompleted()
            }

            let p = MTLRenderPassDescriptor()

            p.colorAttachments[0].texture = target
            p.colorAttachments[0].loadAction = .dontCare
            p.colorAttachments[0].storeAction = .store

            let cb2 = renderer.queue.makeCommandBuffer()!

            _ = renderer.shade(cb2, uniforms, cache, canvas: (width, height), samples: number("--samples", 20), newSky: true, to: p)
            cb2.commit()
            cb2.waitUntilCompleted()

            ts.append(Double(k) * lc[1] * orbit * scale)
            fs.append(flux())
        }

        print("lightcurve (t real M, flux Jy):", zip(ts, fs).map { String(format: "%.0f %.3f", $0, $1) }.joined(separator: ", "))

        let mu = fs.reduce(0, +) / Double(fs.count), sd = (fs.map { ($0 - mu) * ($0 - mu) }.reduce(0, +) / Double(fs.count)).squareRoot()
        var m3s = [Double]()
        var i0 = 0

        while i0 < ts.count {
            var i1 = i0
            while i1 + 1 < ts.count && ts[i1 + 1] - ts[i0] <= 530 { i1 += 1 }

            if i1 - i0 >= 3 {
                let w = Array(fs[i0...i1]), m = w.reduce(0, +) / Double(w.count)
                m3s.append((w.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(w.count)).squareRoot() / m)
            }

            i0 = i1 + 1
        }

        print(String(format: "lightcurve: %.0f M real (%.3f real M per ring M), mean %.3f Jy, σ/μ %.3f overall; M3 (530 M windows) %@ (Sgr A* 2017: 0.03–0.05)",
                     ts.last!, scale, mu, sd / mu, m3s.isEmpty ? "n/a" : m3s.map { String(format: "%.3f", $0) }.joined(separator: " ")))
    }

    /// --flowstats: the fluid grid's over-density Σ/Σ₀ by radius: how much structure the flow has grown
    private func printFlowStatistics() {
        guard arguments.contains("--flowstats") else { return }

        let t = renderer.flow.now, W = FlowGrid.W, H = FlowGrid.H
        var px = [Float](repeating: 0, count: W * H * 4)

        t.getBytes(&px, bytesPerRow: W * 16, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        let g = FlowGrid.grid(renderer.disc)

        for j in stride(from: 0, to: H, by: 32) {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), s0 = pow(max(r, g.rmin) / renderer.disc.RIN, -0.5)
            var m = 0.0, v = 0.0, lo = 1e9, hi = -1e9, vr = 0.0

            for i in 0..<W {
                let o = (j * W + i) * 4, x = Double(px[o]) / s0

                m += x
                v += x * x
                lo = min(lo, x)
                hi = max(hi, x)
                vr += Double(px[o + 1] / px[o])
            }

            m /= Double(W)
            print(String(format: "r %6.2f  mean %.3f  rms %.3f  min %.3f  max %.3f  v_r %+.4f", r, m, sqrt(max(v / Double(W) - m * m, 0)), lo, hi, vr / Double(W)))
        }

        // the field: from the vector potential in the fourth channel, as the shader works it out
        let d = renderer.disc, dphi = 2 * Double.pi / Double(W), cs0 = max(settings.height, 0.05)
        func A(_ i: Int, _ j: Int) -> Double { Double(px[(min(max(j, 0), H - 1) * W + (i + W) % W) * 4 + 3]) }
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: d.RH, beta: g.beta, spin: settings.spin, epi: settings.epicycles) }
        print("  r      β (gas/field)   α_Maxwell   α_Reynolds   B_φ/B_r (rms)")

        for j in stride(from: 16, to: H - 16, by: 32) {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), vk = sqrt(r * grav(r)), cs = cs0 * vk
            var pg = 0.0, pb = 0.0, mx = 0.0, rey = 0.0, br2 = 0.0, bp2 = 0.0, vpm = 0.0, sm = 0.0

            for i in 0..<W {
                let o = (j * W + i) * 4

                vpm += Double(px[o + 2] / px[o]) / r
                sm += Double(px[o])
            }

            vpm /= Double(W)

            for i in 0..<W {
                let o = (j * W + i) * 4, sig = Double(px[o]), vr = Double(px[o + 1]) / sig, vp = Double(px[o + 2]) / (sig * r)
                let br = (A(i + 1, j) - A(i - 1, j)) / (2 * r * dphi), bp = -(A(i, j + 1) - A(i, j - 1)) / (2 * r * g.dl)

                pg += sig * cs * cs
                pb += 0.5 * (br * br + bp * bp)
                mx -= br * bp
                rey += sig * vr * (vp - vpm)
                br2 += br * br
                bp2 += bp * bp
            }

            print(String(format: "%6.2f   %10.3g   %10.3g   %10.3g   %8.2f", r, pb > 0 ? pg / pb : .infinity, mx / pg, rey / pg, sqrt(bp2 / max(br2, 1e-300))))
        }

        if windTest {   // the measured winding against |r dΩ/dr| t, Ω from the gas's own mean orbit
            print("  r     B_φ/B_r measured   |r dΩ/dr| t")

            func om(_ j: Int) -> Double {
                let r = g.rmin * exp((Double(j) + 0.5) * g.dl)
                var m = 0.0

                for i in 0..<W {
                    let o = (j * W + i) * 4
                    m += Double(px[o + 2] / px[o]) / (r * r)
                }

                return m / Double(W)
            }

            for j in stride(from: 96, to: H - 40, by: 32) {
                let r = g.rmin * exp((Double(j) + 0.5) * g.dl)
                var br2 = 0.0, bp2 = 0.0

                for i in 0..<W {
                    let br = (A(i + 1, j) - A(i - 1, j)) / (2 * r * dphi), bp = -(A(i, j + 1) - A(i, j - 1)) / (2 * r * g.dl)

                    br2 += br * br
                    bp2 += bp * bp
                }

                let want = abs((om(j + 2) - om(j - 2)) / (4 * g.dl)) * renderer.flow.time   // r dΩ/dr = dΩ/d ln r
                print(String(format: "%6.2f   %10.3f   %10.3f   (%+.1f%%)", r, sqrt(bp2 / br2), want, 100 * (sqrt(bp2 / br2) / want - 1)))
            }
        }

        // the gas's motions about its ring's mean orbit (by mass), over that orbit's speed and over the grid's sound speed: what the light's
        // shift follows (bakeSwell)
        print("  r      δv_φ rms / v_φ   δv_r rms / v_φ   (in sound speeds: φ, r)")

        for j in stride(from: 16, to: H, by: 32) {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), cs = cs0 * sqrt(r * grav(r))
            var s = 0.0, mr = 0.0, mp = 0.0

            for i in 0..<W {
                let o = (j * W + i) * 4, sig = Double(px[o])

                s += sig
                mr += Double(px[o + 1])
                mp += Double(px[o + 2]) / r
            }

            mr /= s
            mp /= s

            var dr = 0.0, dp = 0.0

            for i in 0..<W {
                let o = (j * W + i) * 4, sig = Double(px[o]), vr = Double(px[o + 1]) / sig, vp = Double(px[o + 2]) / (sig * r)

                dr += sig * (vr - mr) * (vr - mr)
                dp += sig * (vp - mp) * (vp - mp)
            }

            dr = (dr / s).squareRoot()
            dp = (dp / s).squareRoot()

            var xp = 0.0, xr = 0.0

            for i in 0..<W {
                let o = (j * W + i) * 4, sig = Double(px[o])

                xp = max(xp, abs(Double(px[o + 2]) / (sig * r) - mp))
                xr = max(xr, abs(Double(px[o + 1]) / sig - mr))
            }

            print(String(format: "%6.2f   %10.4f   %10.4f      (%.2f, %.2f)   most %.4f %.4f", r, dp / mp, dr / mp, dp / cs, dr / cs, xp / mp, xr / mp))
        }

        print("flow time", renderer.flow.time)
    }

    /// --rates: which rings set the gas's step length (flowRate, 1/M)
    private func printStepRates() {
        guard arguments.contains("--rates") else { return }

        let g = FlowGrid.grid(renderer.disc), p = renderer.flow.rates.contents().bindMemory(to: Float.self, capacity: FlowGrid.H)
        let top = (0..<FlowGrid.H).max { p[$0] < p[$1] }!

        print(String(format: "inner rings split at %d, stepping %d× as often", renderer.flow.split.j, renderer.flow.split.k))
        print(String(format: "fastest ring %d (r %.2f M): %.1f /M   isco %.2f", top, g.rmin * exp((Double(top) + 0.5) * g.dl), p[top], renderer.disc.RIN))
        for j in [0, 5, 10, 20, 30, 45, 60, 100, 200, 300] { print(String(format: "  r %6.2f  %.1f", g.rmin * exp((Double(j) + 0.5) * g.dl), p[j])) }
    }

    /// --shadebench N: shading alone, N frames in a row: median and quartiles (steadier than one min)
    private func benchmarkShading() {
        guard let n = option("--shadebench").flatMap(Int.init) else { return }

        let p = MTLRenderPassDescriptor()

        p.colorAttachments[0].texture = target
        p.colorAttachments[0].loadAction = .dontCare
        p.colorAttachments[0].storeAction = .store

        var ts: [Double] = []

        for _ in 0..<n {
            let cb = renderer.queue.makeCommandBuffer()!

            _ = renderer.shade(cb, uniforms, cache, canvas: (width, height), samples: number("--samples", 20), newSky: false, to: p)
            cb.commit()
            cb.waitUntilCompleted()
            ts.append((cb.gpuEndTime - cb.gpuStartTime) * 1e3)
        }

        ts.sort()
        print(String(format: "shadebench: median %.2f ms  (quartiles %.2f–%.2f, min %.2f) over %d frames", ts[n / 2], ts[n / 4], ts[3 * n / 4], ts[0], n))
    }

    /// --radiobench N: N frames of the radio view with its gas simulated, as the window draws them (Viewport.draw), at most 30 a second: what each
    /// takes, and how fast the gas goes
    private func benchmarkRadioGas() {
        guard let n = option("--radiobench").flatMap(Int.init), renderer.simulatesRadio else { return }

        let p = MTLRenderPassDescriptor()

        p.colorAttachments[0].texture = target
        p.colorAttachments[0].loadAction = .dontCare
        p.colorAttachments[0].storeAction = .store

        var ts: [Double] = [], walls: [Double] = [], from = (t: 0.0, at: Date())

        for i in 0..<(n + 60) {   // (the first 60 get it going)
            let start = Date(), cb = renderer.queue.makeCommandBuffer()!

            renderer.runRadioGas(cb, speed: 1e9)
            _ = renderer.trace(cb, uniforms, into: cache, rows: 0..<height)
            _ = renderer.shade(cb, uniforms, cache, canvas: (width, height), samples: 8, newSky: true, to: p)
            cb.commit()
            cb.waitUntilCompleted()

            let wall = Date().timeIntervalSince(start)
            RunLoop.main.run(until: start.addingTimeInterval(max(1.0 / 30, wall + 1e-4)))   // (the gas's steps are taken note of on the main thread)

            if i == 59 { from = (renderer.radio?.sim.t ?? 0, Date()) }
            if i >= 60 {
                ts.append((cb.gpuEndTime - cb.gpuStartTime) * 1e3)
                walls.append(wall * 1e3)
            }
        }

        guard let g = renderer.radio else { return print("radiobench: no gas for this hole") }

        let took = Date().timeIntervalSince(from.at)
        ts.sort()
        walls.sort()
        print(String(format: "radiobench: %d × %d: %.1f frames a second, each busy %.1f ms (9 in 10 under %.1f), trace and shade %.1f ms (median; 9 in 10 under %.1f); gas %.2f M/s simulated, %.2f shown",
                     width, height, Double(n) / took, walls[n / 2], walls[n * 9 / 10], ts[n / 2], ts[n * 9 / 10], (g.sim.t - from.t) / took, g.rate))
    }

    /// --flux (the radio view of a --preset): the picture's total flux, S = Σ (2kν²/c²) T_b dΩ (T_b as the EHT defines it, Rayleigh–Jeans), at the source's distance
    private func radioFlux() -> (jy: Double, peak: Double, src: Sources.Source)? {
        guard settings.hot, let n = option("--preset"), let src = Sources.all.first(where: { $0.name == n }), let h = renderer.hdr else { return nil }

        let px = pixels(of: h)
        var tb = 0.0, peak = 0.0

        for i in 0..<(h.width * h.height) {
            let v = Double(px[i * 4])

            if v.isFinite {
                tb += v
                peak = max(peak, v)
            }
        }

        let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12   // rad per M
        let pix = settings.fov * Double.pi / 180 * camera.dist / Double(h.width) * tg                       // rad per pixel, at the source
        let jy = 2 * 1.380_649e-16 * settings.nu * settings.nu / (2.997_924_58e10 * 2.997_924_58e10) * tb * 1e9 * pix * pix / 1e-23
        return (jy, peak, src)
    }

    private func printRadioFlux() {
        guard arguments.contains("--flux"), let (jy, peak, src) = radioFlux() else { return }

        print(String(format: "flux at %.0f GHz: %.3g Jy  (peak T_b %.3g×10⁹ K, n_e0 %.3g, R_high %.0f)", settings.nu / 1e9, jy, peak, settings.ne0, settings.rHigh))

        do {   // (the readout's, from reduce's mean T_b: should agree)
            let w = settings.fov * Double.pi / 180 * camera.dist * Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12
            let k: Double = 2 * 1.380_649e-16 * settings.nu * settings.nu / (2.997_924_58e10 * 2.997_924_58e10), sr: Double = w * w * renderer.radioAspect

            print(String(format: "readout's flux: %.3g Jy", k * renderer.meanTb * 1e9 * sr / 1e-23))
        }
    }

    /// --sed (the radio view of a --preset): the hot flow's broadband spectrum (KerrPhysics Comptonization): thermal synchrotron and bremsstrahlung, Comptonized by the
    /// same electrons, from the radio view's own plasma (the preset's, with --ne0/--rhigh/--jet applied), angle-averaged, flat space
    private func printHotFlowSpectrum() {
        guard arguments.contains("--sed"), settings.hot, let n = option("--preset"), let src = Sources.all.first(where: { $0.name == n }) else { return }

        let d = renderer.disc
        var flow = Comptonization.HotFlow(ne0: settings.ne0, h: settings.hotH, beta0: settings.beta0, rHigh: settings.rHigh, rLow: 1, a: settings.spin, q: settings.charge,
                                          jet: settings.supply > 0 ? 0 : settings.jet * Synchrotron.bzPower(a: settings.spin, q: settings.charge),
                                          hotOut: d.state.map { $0.hotFlow || !$0.thinDisc ? d.RTR : 0 } ?? 1e9,
                                          rMax: Env.double("BH_HOTRMAX") ?? 60, mSun: settings.hotMass)

        // --kappa [--kappa-eps ε] [--kappa-rinj r] [--kappa-where all|jet]: κ electrons (Comptonization.Kappa) where 3 < κ ≤ 8
        let kap = arguments.contains("--kappa") || option("--kappa-eps") != nil
        if kap { flow.kappa = Comptonization.KappaModel(eps: number("--kappa-eps", 0), rInj: number("--kappa-rinj", 10), jetOnly: option("--kappa-where") == "jet") }

        var o = Comptonization.Options()

        if let v = option("--sedgrid") {   // (nR,nTh,nDir)
            let p = v.split(separator: ",").compactMap { Int($0) }
            if p.count == 3 { (o.nR, o.nTh, o.nDir) = (p[0], p[1], p[2]) }
        }
        if let v = option("--sedpackets").flatMap(Int.init) { o.packets = v }
        if let v = option("--sedseed").flatMap(UInt64.init) { o.seed = v }

        o.inclination = src.incl.v
        o.printTimings = Env.isSet("BH_CTIME")

        let t0 = Date(), sp = Comptonization.spectrum(flow.medium, o)
        let D = src.distance.v * Sources.parsec, area = 4 * Double.pi * D * D, kev = 1.602_176_634e-9 / Synchrotron.h, tot = sp.total

        print(String(format: "SED of %@'s hot flow (n_e0 %.3g, R_high %.0f, β₀ %.3g, H/r %.2f, jet %.3g, r ≤ %.0f M): midplane τ_es %.2e  (%.1f s)",
                     src.name, settings.ne0, settings.rHigh, settings.beta0, settings.hotH, flow.jet, flow.rMax, flow.midplaneTau, Date().timeIntervalSince(t0)))
        print("      ν (Hz)    νL_ν total   synchrotron  bremsstr.    Compton     (1st, 2nd, 3rd, ≥4th order)                  F_ν (Jy)")

        for i in stride(from: 0, to: sp.nu.count, by: 2) where tot[i] > 0 {
            let f = sp.nu[i]
            print(String(format: "  %.3e  %.3e  %.3e  %.3e  %.3e  (%.2e %.2e %.2e %.2e)  %.3e", f, f * tot[i], f * sp.synch[i], f * sp.brems[i], f * sp.compton[i],
                         f * sp.orders[0][i], f * sp.orders[1][i], f * sp.orders[2][i], f * sp.orders[3][i], tot[i] / area / 1e-23))
        }

        let nir = 2.997_924_58e10 / 2.2e-4

        print(String(format: "230 GHz: %.3g Jy angle-averaged (unscattered alone %.3g Jy), %.3g Jy seen from %.0f° (flat space; the ray-traced picture: --flux); 2.2 µm: %.3g mJy (νL_ν %.3g erg/s)", sp.lnu(at: 2.3e11) / area / 1e-23,
                     (sp.synch[-Comptonization.kLo] + sp.brems[-Comptonization.kLo]) / area / 1e-23, sp.seen[-Comptonization.kLo] / area / 1e-23, src.incl.v, sp.lnu(at: nir) / area / 1e-26, nir * sp.lnu(at: nir)))
        print(String(format: "2–10 keV: %.3g erg/s (Compton %.3g, bremsstrahlung %.3g); total %.3g erg/s (synchrotron %.3g, bremsstrahlung %.3g, Compton %.3g, beyond the grid %.2g); into the hole %.3g of %.3g emitted",
                     sp.band(2 * kev, 10 * kev), sp.band(2 * kev, 10 * kev, sp.compton), sp.band(2 * kev, 10 * kev, sp.brems), sp.luminosity,
                     sp.band(0, .infinity, sp.synch), sp.band(0, .infinity, sp.brems), sp.band(0, .infinity, sp.compton), sp.overflow, sp.swallowed, sp.emitted))

        if let km = flow.kappa {
            // F_ν ∝ ν^α: across 1.65–3.8 µm (H to L′) and at 2.2 µm (±0.1 dex)
            let nuH = 2.997_924_58e10 / 1.65e-4, nuL = 2.997_924_58e10 / 3.8e-4, d = pow(10, 0.1)
            let aHL = log(sp.lnu(at: nuH) / sp.lnu(at: nuL)) / log(nuH / nuL), aK = log(sp.lnu(at: nir * d) / sp.lnu(at: nir / d)) / log(d * d)
            let iK = Int((log10(nir / Comptonization.nuRef) / Comptonization.dex).rounded()) - Comptonization.kLo

            print(String(format: "κ electrons (%@; ε %.3g, r_inj %.0f): NIR index α (F_ν ∝ ν^α) %.2f across 1.65–3.8 µm, %.2f at 2.2 µm; synchrotron's share there %.2f",
                         km.jetOnly ? "jet sheath only, Fromm et al. 2022" : "flow and sheath, Davelaar et al. 2019", km.eps, km.rInj, aHL, aK, sp.synch[iK] / max(tot[iK], 1e-300)))
            print("      r or z (M)   midplane κ, w, Θ_e        sheath wall κ, w, Θ_e")

            for r in [2.5, 4.0, 6.0, 10.0, 20.0, 40.0] {
                let c0 = flow.cell(SIMD3(r, 0, 0)), rh = Kerr.horizon(a: settings.spin, q: settings.charge), rw = 1.6 * rh * (1 + r / rh).squareRoot()
                let c1 = flow.cell(SIMD3(rw, 0, r))

                print(String(format: "      %5.1f        %5.2f %8.3g %8.3g     %5.2f %8.3g %8.3g", r, c0.k0, c0.w0, c0.th0, c1.k1, c1.w1, c1.n1 > 0 ? c1.th1 : 0))
            }
        }
    }

    /// --polstats (the radio view of a --preset): linear polarisation as the EHT measures it (EHT Collaboration 2021, Paper VII): net |m| = |ΣQ + iΣU|/ΣI, and the image average
    /// ⟨|m|⟩ = Σ|P|/ΣI, the latter also after blurring to 20 µas (their 2017 M87*: |m_net| 1–3.7%, ⟨|m|⟩ 5.7–10.7%)
    private func printPolarisation() {
        guard arguments.contains("--polstats"), settings.hot, let n = option("--preset"), let src = Sources.all.first(where: { $0.name == n }), let h = renderer.hdr else { return }

        let w = h.width, hh = h.height, px = pixels(of: h)
        var I = [Double](repeating: 0, count: w * hh), Q = I, U = I

        for i in 0..<(w * hh) {
            let a = Double(px[4 * i]), q = Double(px[4 * i + 1]), u = Double(px[4 * i + 2])

            if a.isFinite && q.isFinite && u.isFinite {
                I[i] = a
                Q[i] = q
                U[i] = u
            }
        }

        func stats(_ I: [Double], _ Q: [Double], _ U: [Double]) -> (Double, Double) {
            let si = I.reduce(0, +), sq = Q.reduce(0, +), su = U.reduce(0, +)
            let sp: Double = zip(Q, U).map { (q: Double, u: Double) -> Double in (q * q + u * u).squareRoot() }.reduce(0, +)

            return ((sq * sq + su * su).squareRoot() / max(si, 1e-30), sp / max(si, 1e-30))
        }

        let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v)   // µas per M
        let pixUas = settings.fov * Double.pi / 180 * camera.dist / Double(w) * tg, sig = 20 / 2.3548 / pixUas   // (FWHM 20 µas, in pixels)
        let rad = Int((3 * sig).rounded(.up)), ker = (-rad...rad).map { exp(-0.5 * Double($0 * $0) / (sig * sig)) }, ks = ker.reduce(0, +)

        func blur(_ a: [Double]) -> [Double] {
            var t = [Double](repeating: 0, count: w * hh), o = t

            for y in 0..<hh {
                for x in 0..<w {
                    var v = 0.0

                    for k in -rad...rad {
                        let xx = x + k
                        if xx >= 0 && xx < w { v += ker[k + rad] * a[y * w + xx] }
                    }

                    t[y * w + x] = v / ks
                }
            }

            for y in 0..<hh {
                for x in 0..<w {
                    var v = 0.0

                    for k in -rad...rad {
                        let yy = y + k
                        if yy >= 0 && yy < hh { v += ker[k + rad] * t[yy * w + x] }
                    }

                    o[y * w + x] = v / ks
                }
            }

            return o
        }

        if Env.isSet("BH_HOTCOUNT") {
            let n = Double(w * hh), on = I.filter { $0 > 0 }.count
            print(String(format: "hotcount: steps %.1f, hot() calls %.1f, entries %.2f a ray (mean over %d px)", I.reduce(0, +) / n, Q.reduce(0, +) / n, U.reduce(0, +) / n, on))
        }

        let (n0, m0) = stats(I, Q, U), bI = blur(I), bQ = blur(Q), bU = blur(U), (_, m1) = stats(bI, bQ, bU)

        // β₂ (Palumbo, Wong & Prather 2020): the polarisation's m = 2 Fourier mode round the ring, Σ P e^{−2iφ} / Σ I, within 40 µas of
        // the hole, from the 20 µas image. Its phase is unchanged by turning the picture; a mirror flips its sign. χ and φ are both taken
        // anticlockwise from the screen's x axis (the ticks' convention): on the sky both are from north through east, each 90° on,
        // and the shifts cancel in P e^{−2iφ}. EHT 2021 Paper VIII, M87* 2017: |β₂| 0.04–0.07, arg β₂ −163° to −129°, for a flow
        // turning clockwise on the sky; one turning anticlockwise, as from above its spin axis, gives the mirror, +129° to +163°
        var br = 0.0, bi = 0.0, si = 0.0
        let rmax = 40 / pixUas, cx = Double(w) / 2, cy = Double(hh) / 2

        for y in 0..<hh { for x in 0..<w {
            let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), rho = (dx * dx + dy * dy).squareRoot()
            guard rho <= rmax else { continue }

            let i = y * w + x, ph = atan2(dy, dx), c = cos(2 * ph), sn = sin(2 * ph)

            br += bQ[i] * c + bU[i] * sn
            bi += bU[i] * c - bQ[i] * sn
            si += bI[i]
        } }

        let b2 = (br * br + bi * bi).squareRoot() / max(si, 1e-30), b2arg = atan2(bi, br) * 180 / Double.pi
        print(String(format: "beta2: |β₂| %.3f, arg β₂ %+.0f° (EHT 2017 M87*: 0.04–0.07, −163° to −129° clockwise on the sky; +129° to +163° mirrored)", b2, b2arg))

        do {   // the ring's diameter: twice the radius where the 20 µas image, averaged round the hole, peaks (in 0.5 µas bins, to 60 µas);
               // EHT: M87* 42 ± 3 µas (2019 Paper VI), Sgr A* 51.8 ± 2.3 µas (2022 Paper IV)
            let nb = 120
            var sum = [Double](repeating: 0, count: nb), cnt = sum

            for y in 0..<hh { for x in 0..<w {
                let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), ru = (dx * dx + dy * dy).squareRoot() * pixUas, b = Int(ru / 0.5)

                if b < nb {
                    sum[b] += bI[y * w + x]
                    cnt[b] += 1
                }
            } }

            // the diameter from the image itself (the photon ring and the emission at it), and how bright the middle is: by the EHT's
            // fit of a crescent (f_c: M87* < 0.1, 2019 Paper VI), and straight from the 20 µas image, at its centre over at the ring's
            // radius. The second isn't f_c: the beam alone fills a black hole in a thin ring to 0.47 at 37.5 µas, 0.29 at 42
            var rawS = [Double](repeating: 0, count: nb)

            for y in 0..<hh {
                for x in 0..<w {
                    let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), b = Int((dx * dx + dy * dy).squareRoot() * pixUas / 0.5)
                    if b < nb { rawS[b] += I[y * w + x] }
                }
            }

            let rawP = (0..<nb).map { cnt[$0] > 0 ? rawS[$0] / cnt[$0] : 0 }, kr = (4..<nb).max { rawP[$0] < rawP[$1] }!
            let blurP = (0..<nb).map { cnt[$0] > 0 ? sum[$0] / cnt[$0] : 0 }, fc = blurP[0...3].reduce(0, +) / 4 / max(blurP[kr], 1e-30)

            let across = 2 * (Double(kr) + 0.5) * 0.5
            print(String(format: "ring: diameter %.1f µas (where the image, averaged round the hole, peaks); middle at 20 µas, as blurred, %.2f of the ring (EHT M87*: 42 ± 3 µas; Sgr A*: 51.8 ± 2.3 µas)", across, fc))

            let side = min(w, hh), x0 = (w - side) / 2, y0 = (hh - side) / 2
            var square = [Double]()

            for y in (y0..<y0 + side).reversed() { square += bI[(y * w + x0)..<(y * w + x0 + side)] }

            if let c = Crescent.fit(square, width: side, pixel: pixUas, beam: 20, guess: across) {
                print(String(format: "crescent: diameter %.1f µas, width %.2f of it, middle f_c = %.2f, off the 20 µas image by %.1f%% of its peak (EHT M87*: 43 µas, < 0.5, < 0.1)", c.diameter, c.width, c.floor, 100 * c.residual))
            } else { print("crescent: none to fit") }

            let prof = blurP, k = prof.indices.max { prof[$0] < prof[$1] }!
            var rp = (Double(k) + 0.5) * 0.5   // (refined by a parabola through the peak and its neighbours)

            if k > 0 && k < nb - 1 {
                let a = prof[k - 1], b = prof[k], c = prof[k + 1], d = a - 2 * b + c
                if d < 0 { rp += 0.25 * (a - c) / d }
            }
            if Env.isSet("BH_RINGPROF") { print(String(format: "(peak of the 20 µas image's profile: %.1f µas across)", 2 * rp)) }

            if Env.isSet("BH_RINGPROF") {
                var raw = [Double](repeating: 0, count: nb)

                for y in 0..<hh {
                    for x in 0..<w {
                        let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), b = Int((dx * dx + dy * dy).squareRoot() * pixUas / 0.5)
                        if b < nb { raw[b] += I[y * w + x] }
                    }
                }

                print("ring profile (r µas: blurred, raw):", stride(from: 0, to: nb, by: 8).map { String(format: "%.0f: %.2f %.2f", Double($0) * 0.5, prof[$0], cnt[$0] > 0 ? raw[$0] / cnt[$0] : 0) }.joined(separator: "  "))
            }
        }

        print(String(format: "polarisation: net |m| %.1f%%, ⟨|m|⟩ %.1f%% per pixel (%.2f µas), %.1f%% at 20 µas (EHT 2017 M87*: net 1–3.7%%, ⟨|m|⟩ 5.7–10.7%%)", 100 * n0, 100 * m0, pixUas, 100 * m1))
    }

    /// With a telescope beam (the radio view's `beam`): the ring fitted to the picture. --beamcheck: the beam's spreading against the same
    /// Gaussian summed directly over every pixel, at 200 places
    private func measureBeam() {
        guard let s = renderer.spread, let h = renderer.hdr else { return }

        let start = DispatchTime.now().uptimeNanoseconds, fit = Renderer.fitRing(s, beam: settings.beam), ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6

        if let f = fit {
            let real = radioSource(), k = real?.uas ?? 1, unit = real == nil ? "M" : "µas"
            print(String(format: "ring at a beam of %.1f %@: diameter %.1f, width %.1f, middle f_c = %.2f, asymmetry %.2f, brightest %.0f° left of up", settings.beam * k, unit, f.diameter * k, f.width * f.diameter * k, f.floor, f.asymmetry, f.angle))
        } else { print("ring: none to fit") }
        guard arguments.contains("--beamcheck") else { return }

        print(String(format: "fit: %.1f ms, of %d × %d", ms, s.w, s.h))

        let px = pixels(of: h), W = h.width, H = h.height, n = W / s.w + (W % s.w == 0 ? 0 : 1), sigma = settings.beam / 2.354_82 / (s.cell / Double(n))
        let map = s.map.contents().bindMemory(to: Float.self, capacity: s.w * s.h), N = Double(n)
        let peak = (0..<s.w * s.h).map { Double(map[$0]) }.max()!
        var worst = 0.0

        // (the cells, before the spline that reads them, are the picture spread by σ less the spline's own share)
        let here = n == 1 ? sigma : sqrt(sigma * sigma - N * N / 3)

        for i in 0..<200 {
            let cx = (37 * i + 11) % (s.w - 1), cy = (61 * i + 7) % (s.h - 1), x0 = (Double(cx) + 0.5) * N - 0.5, y0 = (Double(cy) + 0.5) * N - 0.5
            var sum = 0.0, all = 0.0

            for y in 0..<H { for x in 0..<W {
                let d = (Double(x) - x0) * (Double(x) - x0) + (Double(y) - y0) * (Double(y) - y0)
                guard d < 36 * here * here else { continue }

                let w = exp(-0.5 * d / (here * here))
                sum += w * Double(px[4 * (y * W + x)])
                all += w
            } }

            worst = max(worst, abs(sum / all - Double(map[cy * s.w + cx])) / peak)
        }

        print(String(format: "beam: σ %.1f pixels, in cells of %d; off the direct sum by %.3f%% of the peak at most", sigma, n, 100 * worst))
    }

    /// --ringcheck (docs/command-line.md has the settings): the radio view cut down to a thin ring of gas on circular orbits, its ticks
    /// against the published ring model's (KerrPhysics RingModel, Narayan et al. 2021)
    private func checkRing() {
        guard arguments.contains("--ringcheck"), settings.hot, settings.pol, settings.spin == 0, settings.charge == 0, let h = renderer.hdr else { return }

        let R = 0.5 * ((Env.double("BH_HOTRMIN") ?? 0) + (Env.double("BH_HOTRMAX") ?? 30)), px = pixels(of: h), tilt = acos(camera.C.z / camera.dist)
        let perM = Double(h.width) / (settings.fov * .pi / 180 * camera.dist)

        // a circular orbit's speed past someone at rest there, and the shader's field (bBL, hot) in the gas's own frame
        let beta = 1 / (R - 2).squareRoot(), pitch = settings.pitch * .pi / 180
        let eta = atan2(cos(pitch) / (1 - beta * beta).squareRoot(), -sin(pitch) / (1 - 2 / R).squareRoot())
        var worst = 0.0, sum = 0.0, seen = 0

        for i in 0..<72 {
            let t = RingModel.tick(R: R, inclination: tilt, beta: beta, chi: .pi / 2, eta: eta, phi: 2 * .pi * (Double(i) + 0.5) / 72)
            let x = Int(0.5 * Double(h.width) + t.at.x * perM), y = Int(0.5 * Double(h.height) - t.at.y * perM)
            guard x >= 0, y >= 0, x < h.width, y < h.height else { continue }

            let at = 4 * (y * h.width + x), q = Double(px[at + 1]), u = Double(px[at + 2])
            guard q * q + u * u > 0 else { continue }

            let off = abs(remainder(0.5 * atan2(u, q) - t.angle, .pi)) * 180 / .pi

            worst = max(worst, off)
            sum += off
            seen += 1
        }

        print(String(format: "ring at %.1f M seen from %.0f°, %.2f c: %d of 72 ticks seen, off the published model by %.2f° on average, %.2f° at most", R, tilt * 180 / .pi, beta, seen, sum / Double(max(seen, 1)), worst))
    }

    /// What the picture shows of the hole and the viewer, as the readouts have it
    private func printSummary() {
        print(String(format: "r = %.2f M   gas %.1f ms   trace %.1f ms   shade %.1f ms", camera.dist, bakeMs < 1e9 ? bakeMs : 0, traceMs, shadeMs))
        coronaPrefill(settings.supply, settings.mass, settings.spin, settings.charge, settings.torque)   // (a still prints once: solved now, not in the background)
        for f in holeFacts(renderer.disc) + (tide(camera, renderer.disc).map { [Fact("Tides, head to foot", sci($0) + " g")] } ?? []) + flowFacts(renderer.disc) { print("\(f.name): \(f.value)") }
    }

    /// Saves the picture, scaled down to the size asked for, and ends the program
    private func save() -> Never {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let big = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: srgb, bitmapInfo: info)!

        target.getBytes(big.data!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let out = CGContext(data: nil, width: size[0], height: size[1], bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info)!

        out.interpolationQuality = .high
        out.draw(big.makeImage()!, in: CGRect(x: 0, y: 0, width: size[0], height: size[1]))

        do { try NSBitmapImageRep(cgImage: out.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)) }
        catch { fail(error.localizedDescription) }

        exit(0)
    }
}

