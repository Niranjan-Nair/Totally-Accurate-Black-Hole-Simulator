// The live picture: decides each frame what to trace again, at what resolution and with how many samples, to stay within the GPU budget.
import Metal
import MetalKit
import simd
import KerrPhysics

/// The interactive view. While the camera moves, rays are traced every frame at whatever resolution fits the time budget.
/// When it stops, a full-resolution set is traced a strip at a time and then only re-lit.
final class Viewport: NSObject, MTKViewDelegate {
    private var lastLog = 0.0
    let renderer: Renderer
    var flight = Flight.opening, input: () -> Input = { Input() }, onFrame: (Cam, Flight, String) -> Void = { _, _, _ in }
    var paused = false
    let wallpaper: Bool
    var rates: (fps: Double, gpu: Double, gas: Double, w: Int, h: Int) = (0, 0, 0, 0, 0)   // how fast it is drawn, for the panel
    private var finished = 0                   // frames drawn at full sharpness
    var ready: Bool { finished > 40 }
    func refresh() { finished = 0 }

    /// GPU seconds a frame. The wallpaper's few are for pictures that are traced once and then sharpen; the radio view's is traced whole every
    /// frame, and gets two thirds of the time between them (at less, the GPU slows its clock and takes as long over a quarter of the pixels)
    private var budget: Double { max(preferences.budget / 1e3, wallpaper && settings.hot ? 0.65 / Double(preferences.fps) : 0) }
    private var pixels: Double { preferences.pixels * 1e6 }
    private var lit = settings, next: Flight?, hole = D2(settings.spin, settings.charge)   // what the rays were last traced for; a view to jump to
    var pace = 1.0                             // how fast the disc runs, next to its own speed
    private var live: RayCache?, full: RayCache?
    private var traces = 0                     // which set of full-resolution rays is being traced, so a late reading can't spoil a newer one
    private var last: Flight?, still = 0, rowsDone = 0, scale = 0.5, time = 0.0, clock = CACurrentMediaTime()
    private var gpuDone = 0.0, liveSamples = 8.0
    private var half = 1                       // which half of the hot flow's pixels was traced last (1, 2)
    private var density = 0.0, liveArea = 0   // pieces a pixel the last live rays needed (to size the next caches), and how many pixels they were
    private var gpuMs = 0.0, fps = 60.0, samples = 9.0, shown: RayCache?
    private let inFlight = DispatchSemaphore(value: 2)
    private static let maxScale = 0.8

    init(_ renderer: Renderer, wallpaper: Bool = false) {
        if Renderer.fpsLog {
            print("fpslog: on (a line every 2 s while the window draws)")
            fflush(stdout)
        }

        self.renderer = renderer
        self.wallpaper = wallpaper
    }

    func show(_ s: Settings, from f: Flight? = nil) {
        if let f { next = f }

        renderer.apply(s) { [weak self] in
            guard let v = self else { return }
            if let f = v.next {
                v.flight = f
                v.next = nil
            }

            if v.hole != D2(settings.spin, settings.charge) {   // a different spacetime: a fall can't carry on in it, and the horizon may have come closer
                v.hole = D2(settings.spin, settings.charge)
                v.renderer.clearApples()
                if v.flight.mode != .free { v.flight = .opening }
            }

            let l = length(v.flight.P), least = v.renderer.disc.RH + 0.6
            if v.flight.mode == .free && l < least { v.flight.P *= least / l }

            v.finished = 0
        }
    }

    func restart() {
        live = nil
        full = nil
        last = nil
        finished = 0
    }

    /// Lets go of an apple from where the camera is
    func dropApple() { renderer.drop { [unowned self] in flight } }

    /// The apples' clock: the disc's, as both are seen from afar (they freeze together, too); while the camera itself falls, the time its
    /// own fall takes, so that the two fall side by side as they should. Far out, where a fall takes hours of it, it runs as the slingshot's does
    private func ageApples(_ dt: Double, from chart: Double) {
        guard let a = renderer.apples.last else { return }

        if flight.mode == .falling {
            renderer.appleTime += max(flight.chart - chart, 0)
            return
        }
        guard !paused else { return }

        var rate = settings.speed * pace

        if let x = a.radius(at: renderer.appleTime), rate > 0 {
            let k = min(max((x - 50) / 50, 0), 1)
            rate = max(rate, pow(x, 1.5) / (3 * 2.0.squareRoot()) * k * k * (3 - 2 * k))
        }

        renderer.appleTime += min(dt, 0.1) * rate
    }

    /// Lets go of everything that only this view needs, so it holds no memory while it isn't drawing; the next frame makes it all again
    func release() {
        restart()
        shown = nil
        renderer.releaseCanvas()
    }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) { restart() }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = now - clock
        clock = now
        let chart = flight.chart

        flight.step(dt, input(), renderer.disc)
        ageApples(dt, from: chart)

        let wide = settings.wide || flight.sling ? 1.0 : 0.0
        renderer.bars += (wide - renderer.bars) * (1 - exp(-min(dt, 0.1) / 0.5))
        if abs(wide - renderer.bars) < 0.002 { renderer.bars = wide }
        if !paused { time += min(dt, 0.1) * settings.speed * pace }
        guard view.window?.occlusionState.contains(.visible) == true || (wallpaper && !ready) else { return }   // don't burn battery unseen

        let W = Int(view.drawableSize.width), H = Int(view.drawableSize.height)
        guard W > 16, H > 16 else { return }

        inFlight.wait()

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let cb = renderer.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }

        let cam = flight.camera()
        var u = renderer.uniforms(cam, time: time, refWidth: Double(view.bounds.width))
        let fit = min(1, sqrt(pixels / Double(W * H))), FW = Int(Double(W) * fit), FH = Int(Double(H) * fit)

        // the wallpaper's camera holds still, so its quick live picture is only seen for a moment before the full one replaces it:
        // it needn't be sharper than that, and once the full one is up it isn't needed at all
        let top = wallpaper ? min(Viewport.maxScale, fit) : Viewport.maxScale

        scale = min(scale, top)
        renderer.runRadioGas(cb, speed: paused ? 0 : settings.speed * pace)
        renderer.bake(cb, u)

        if renderer.awaitsRadio {   // (black, not the formulas' flow: that would show another picture for a moment)
            last = nil
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            cb.present(drawable)
            cb.addCompletedHandler { [weak self] _ in self?.inFlight.signal() }
            cb.commit()
            onFrame(cam, flight, "loading the gas")
            return
        }

        u.stale.x = u.film.w - renderer.mapTime
        // The hot flow turns, and its hotspot orbits: its rays are traced again every frame. With the view and the look as they were, only half
        // of them are, a checkerboard of pixels, the other half each time: none is older than a frame, and a frame is a few hundredths of an M
        // of the gas's time (the light's whole way here, a thousand M, is already left out: "fast light"), over which it moves a small part of
        // a pixel. So twice as many pixels in the same time
        let turning = settings.hot && !paused && settings.speed > 0
        var traced = false, wanted: MTLBuffer?, fullDone = false, halved = false

        // (these don't change what the rays meet)
        var like = settings

        like.exposure = lit.exposure
        like.glare = lit.glare
        like.speed = lit.speed
        like.beam = lit.beam
        like.flare = lit.flare
        like.grain35 = lit.grain35
        like.wide = lit.wide

        // Only one set of rays is kept at a time, as most of the memory is theirs: the live ones are let go once the full picture
        // is up, and the full ones as soon as the view changes (they no longer match it). Each is made with room for as many pieces
        // a pixel as the live rays last needed, so that it seldom has to be traced twice.
        func room(_ pixels: Int) -> UInt32? { density > 0 ? UInt32(density * Double(pixels) * 1.1) : nil }
        if live == nil && (flight != last || like != lit || rowsDone < FH) { last = nil }

        if turning, let live, flight == last, like == lit, live.w == Int(Double(W) * scale), live.h == Int(Double(H) * scale) {
            half = 3 - half
            halved = true
            traced = true
            wanted = renderer.trace(cb, u, into: live, rows: 0..<live.h, half: half)
            traces += 1
        } else if turning { last = nil }

        if !halved && (flight != last || like != lit) {
            last = flight
            lit = like
            still = 0
            rowsDone = 0
            traced = true

            if full != nil {
                if shown === full { shown = nil }

                full = nil
            }

            let w = Int(Double(W) * scale), h = Int(Double(H) * scale)
            if live == nil { live = RayCache(renderer.dev, pixels: w * h, room: room(w * h)) }

            let live = live!

            live.w = w
            live.h = h
            live.fit(w * h)
            wanted = renderer.trace(cb, u, into: live, rows: 0..<live.h)
            traces += 1
        } else if !halved {
            still += 1

            if still > 5 && rowsDone < FH {
                if full == nil { full = RayCache(renderer.dev, pixels: FW * FH, room: room(FW * FH)) }

                full!.w = FW
                full!.h = FH

                let n = min(FH - rowsDone, max(8, max(liveArea, 1) / FW / 2))
                let w = renderer.trace(cb, u, into: full!, rows: rowsDone..<rowsDone + n)

                rowsDone += n

                if rowsDone >= FH {
                    wanted = w
                    fullDone = true
                }
            }
        }

        guard let src = rowsDone >= FH ? full : live else {
            inFlight.signal()
            return
        }

        let gen = traces, cache = fullDone ? full : live

        // a still picture gets as many samples as there is time for
        let n = traced ? liveSamples : samples, newSky = traced || shown !== src, settled = !traced && !newSky && src === full

        shown = src
        if settled || (settings.hot && traced) { finished += 1 }   // (the hot flow's are never settled while it turns)
        if settled && finished == 1 { self.live = nil }   // (made again if the view changes)

        // the picture's textures need only be as big as the picture can get: no bigger than the window, nor than the most traced
        let canvas = (min(W, max(FW, Int(Double(W) * top) + 1)), min(H, max(FH, Int(Double(H) * top) + 1)))
        let sums = renderer.shade(cb, u, src, canvas: canvas, samples: n, newSky: newSky, to: pass)
        let spread = renderer.spread
        if newSky && src === full { src.dirs = nil }   // (its sky is drawn, and stays until the rays change: tracing them again makes these again)

        cb.present(drawable)
        cb.addCompletedHandler { [weak self] cb in
            let from = cb.gpuStartTime, to = cb.gpuEndTime
            self?.inFlight.signal()
            DispatchQueue.main.async {
                guard let s = self else { return }

                // (frames overlap on the GPU: count only this one's share; and the gas's, 2-D and 3-D, in their own buffers)
                let t = to - max(from, s.gpuDone) + (s.renderer.gasMs.flow + s.renderer.gasMs.deep) / 1e3
                s.gpuDone = to

                if let w = wanted, let c = cache {   // too little room for the gas the rays pass through: make more, and trace them again
                    let n = w.contents().load(as: UInt32.self)

                    if c === s.live {
                        s.density = Double(n) / Double(max(c.w * c.h, 1))
                        s.liveArea = c.w * c.h
                    }
                    if c.grow(n) && gen == s.traces { if c === s.full { s.rowsDone = 0 } else { s.last = nil } }
                }

                s.renderer.expose(s.renderer.reading(sums), dt: dt)
                if settings.hot { s.renderer.noteRadio(sums) }
                if let spread { s.renderer.noteRing(spread) }

                s.gpuMs += 0.1 * (t * 1e3 - s.gpuMs)
                if settled && t > 0 && (t > s.budget * 1.07 || t < s.budget * 0.85) { s.samples = min(max(s.samples * (t > s.budget ? 0.97 : 1.01), preferences.samples), 30) }

                if traced && t > 0 && (halved || !turning) {   // steer the resolution towards the time budget, quick to drop, slow to climb, so it doesn't hunt
                    let k = sqrt(s.budget / t)

                    if s.scale > top - 0.01 && k > 1.1 { s.liveSamples = min(s.liveSamples * 1.03, 24) }   // as sharp as it gets: sample more
                    else if k < 0.97 && s.liveSamples > 8 { s.liveSamples = max(s.liveSamples * 0.93, 8) }
                    else if k < 0.94 || k > 1.2 { s.scale = min(max(s.scale * (1 + 0.15 * (min(max(k, 0.5), 1.5) - 1)), 0.25), top) }
                }
            }
        }

        cb.commit()

        // an even 30 looks smoother than anything between that and 60
        let pace = wallpaper || preferences.fps <= 30 ? preferences.fps : gpuMs > 15.5 ? 30 : gpuMs < 12 ? preferences.fps : view.preferredFramesPerSecond
        if pace != view.preferredFramesPerSecond { view.preferredFramesPerSecond = pace }

        fps += 0.05 * (1 / max(dt, 1e-3) - fps)

        if Renderer.fpsLog, CACurrentMediaTime() - lastLog > 2 {   // BH_FPSLOG: the frame rate to standard output, every 2 s
            lastLog = CACurrentMediaTime()
            print(String(format: "fpslog %.1f fps  GPU %.1f ms (gas %.1f, 3-D %.1f)  %d × %d", fps, gpuMs, renderer.gasMs.flow, renderer.gasMs.deep, src.w, src.h) + (renderer.radio.map { String(format: "  radio gas %.2f M/s, at %.1f M", $0.rate, $0.shownAt) } ?? ""))
            fflush(stdout)
        }

        rates = (fps, gpuMs, renderer.gasMs.flow + renderer.gasMs.deep, src.w, src.h)
        onFrame(cam, flight, String(format: "%.0f fps   GPU %.1f ms (gas %.1f", fps, gpuMs, renderer.gasMs.flow) + (renderer.deep == nil ? "" : String(format: ", 3-D %.1f", renderer.gasMs.deep)) + String(format: ")   %d × %d", src.w, src.h) + (Renderer.verbose ? String(format: "   samples %.1f   canvas %d × %d   window %d × %d   full %d rows", n, canvas.0, canvas.1, W, H, rowsDone) + memory : ""))
    }

    /// What the GPU holds, MB: all of it, and the ray caches' records, directions and pieces (BH_STATS)
    private var memory: String {
        func mb(_ b: MTLBuffer?) -> Double { Double(b?.allocatedSize ?? 0) / 1048576 }
        func cache(_ c: RayCache?) -> String { c.map { String(format: "%.0f+%.0f+%.0f", mb($0.recs), mb($0.dirs), mb($0.pool)) } ?? "-" }
        return String(format: "   GPU memory %.0f MB (live %@, full %@)", Double(renderer.dev.currentAllocatedSize) / 1048576, cache(live), cache(full))
    }
}
