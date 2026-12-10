import AppKit
import MetalKit
import IOKit.ps
import KerrPhysics

let args = CommandLine.arguments
func opt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func num(_ name: String, _ d: Double) -> Double { opt(name).flatMap(Double.init) ?? d }

// (the app's settings go into effect once it runs; stills start from the defaults, changed by e.g. --look '{"spin": 0.5, "edge": 30}')
if let l = opt("--look") {
    guard let new = try? JSONSerialization.jsonObject(with: Data(l.utf8)), let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())),
          let d = try? JSONSerialization.data(withJSONObject: over(base, new)), let s = try? JSONDecoder().decode(Settings.self, from: d) else { fputs("--look wants JSON, with the names in Settings.swift\n", stderr); exit(1) }
    cfg = s.sane
}
// --preset NAME: one of the real black holes, as the panel's menu sets it up (over --look)
var presetFlight: Flight?
if let n = opt("--preset") {
    guard let src = Sources.all.first(where: { $0.name == n }) else { fputs("--preset: one of \(Sources.all.map(\.name))\n", stderr); exit(1) }
    let (l, f) = cfg.preset(src); cfg = l; presetFlight = f
    if let v = opt("--ne0").flatMap(Double.init) { cfg.ne0 = v }; if let v = opt("--rhigh").flatMap(Double.init) { cfg.rHigh = v }; if let v = opt("--beta0").flatMap(Double.init) { cfg.beta0 = v }   // (to fit them)
    if let v = opt("--jet").flatMap(Double.init) { cfg.jet = v }   // (the jet sheath's strength, over the preset's)
    if args.contains("--visible") { cfg.hot = false }   // (the preset's hole in visible light, the radio view off)
}
if args.contains("--3c273") { let (l, f) = cfg.quasar3C273(); cfg = l; presetFlight = f }
if args.contains("--quasar") { let (l, f) = cfg.quasarTemplate(); cfg = l; presetFlight = f }   // (the panel's template quasar)
if args.contains("--gargantua") { let (l, f) = cfg.gargantua(); cfg = l; presetFlight = f }   // (the panel's Gargantua)
if let v = opt("--phi").flatMap(Double.init) { cfg.flux = v; cfg = cfg.sane }   // (the magnetic flux the gas carries, over a preset's)
// (--wall NAME: one of the saved wallpapers, as it is set up: its view and its look, and the wallpaper's gas detail; --wallid ID:
// the same, by its id, as names can repeat)
let wallStill = opt("--wallid").flatMap { i in Saved.load().wallpapers.first { $0.id.uuidString == i } } ?? opt("--wall").flatMap { n in Saved.load().wallpapers.first { $0.name == n } }
if let w = wallStill { cfg = w.look.sane; prefs.gas = Saved.load().wall.gas }
let isWallpaper = Bundle.main.bundleIdentifier == "local.blackhole.wallpaper" && opt("--render") == nil
if isWallpaper { let s = Saved.load(); cfg = s.wallpaper.look.sane; prefs = s.wall }

// --qsed [--kte keV]: the quasar's spectrum, disc and corona (KerrPhysics Corona), for the settings as a still would have them (--look,
// --preset; the supply sets the disc as `sane` does). With no supply, the one that gives the disc its brightness setting.
if args.contains("--qsed") {
    let sup = cfg.supply > 0 ? cfg.supply : Accretion.supply(forEddington: cfg.light, mSun: cfg.mass, a: cfg.spin, q: cfg.charge, j: cfg.torque)
    let tq = Date(); _ = Corona.sed(supply: sup, mSun: cfg.mass, a: cfg.spin, q: cfg.charge, j: cfg.torque, kTe: num("--kte", Corona.assumedKTe))
    if Renderer.verbose { print(String(format: "corona solve: %.0f ms", Date().timeIntervalSince(tq) * 1000)) }
    // --lamp h,R_s: a compact corona, a sphere of radius R_s at height h (r_g), instead of the slab
    let lampV = CommandLine.arguments.firstIndex(of: "--lamp").flatMap { i in i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1].split(separator: ",").compactMap { Double($0) } : nil }
    let lamp: (h: Double, rs: Double)? = lampV.flatMap { $0.count == 2 ? (h: $0[0], rs: $0[1]) : nil }
    guard let q = Corona.sed(supply: sup, mSun: cfg.mass, a: cfg.spin, q: cfg.charge, j: cfg.torque, kTe: num("--kte", Corona.assumedKTe), lamp: lamp, bending: !CommandLine.arguments.contains("--flatlamp")) else {
        print(String(format: "No thin disc reaches inside %.0f M at %.3g M☉/yr onto %.3g M☉: no disc–corona spectrum (a hot flow isn't modelled here)", Corona.size, sup, cfg.mass)); exit(0)
    }
    print(String(format: "Quasar SED: %.3g M☉, spin %.2f, fed %.3g M☉/yr: L = %.3g erg/s (rings), %.3g L_Edd", cfg.mass, cfg.spin, sup, q.lDisc, q.eddington))
    print("      ν (Hz)      E (keV)     λ (Å)     ν L_ν (erg/s)")
    var lnu = log10(1e14)
    while lnu <= log10(2.5e20) + 1e-9 {
        let nu = pow(10, lnu), v = nu * q.lnu(nu)
        print(String(format: "  %10.3e  %10.3e  %9.3g   %10.3e", nu, nu * 6.62607e-27 / 1.602176634e-9, 2.998e18 / nu, v)); lnu += 0.25
    }
    print(String(format: "Corona: f = %.3f of the power (Duras et al. 2020), R_c = %.1f M, amplification A = %.3f", q.fraction, q.radius, q.amplification))
    print(String(format: "  kT_e = %.0f keV (assumed), τ = %.3f (derived), y = %.3f, Γ = %.3f (2–10 keV; ZJM96 formula %.3f), cutoff (1/e) %.0f keV", q.kTe, q.tau, q.y, q.gamma, q.gammaAnalytic, q.eCut))
    print(String(format: "  L_seed %.3g, L_corona %.3g (half seen), reflected %.3g erg/s", q.lSeed, q.lOut, q.lReflected))
    print(String(format: "  L_2keV %.3g erg/s/Hz, L_2500Å %.3g erg/s/Hz, α_ox = %.3f; L(2–10 keV) %.3g erg/s, L_bol/L(2–10) = %.1f", q.l2keV, q.l2500, q.alphaOx, q.l2to10, q.lDisc / q.l2to10))
    let lam = q.eddington, l25 = log10(q.l2500)
    print("Observed relations (not fitted to):")
    print(String(format: "  Γ: Shemmer et al. 2008  0.31 log λ + 2.11 = %.2f;  Brightman et al. 2013  0.32 log λ + 2.27 = %.2f  (slopes ~0.3 checked; intercepts not)", 0.31 * log10(lam) + 2.11, 0.32 * log10(lam) + 2.27))
    print(String(format: "  α_ox: Just et al. 2007  −0.140 log L_2500 + 2.705 = %.3f;  L_2keV: Lusso & Risaliti 2016 (coefficients unchecked: 0.642 is a 2025 fit)  10^(0.642 log L_2500 + 6.965) = %.3g", -0.140 * l25 + 2.705, pow(10, 0.642 * l25 + 6.965)))
    print(String(format: "  L_bol/L(2–10): Duras et al. 2020  %.1f;  cutoff: Ricci et al. 2017/2018 E_c ~ 100–300 keV (median ~200)", 7.51 * (1 + pow(lam / 0.05, 0.61))))
    exit(0)
}

// --presets: what each preset sets, and what its physics then gives (the disc's thickness and opacity, the jets' power)
if args.contains("--presets") {
    var all = Sources.all.map { ($0.name, Settings().preset($0).0) }
    all.append(("3C 273", Settings().quasar3C273().0)); all.append(("Template quasar", Settings().quasarTemplate().0)); all.append(("Gargantua", Settings().gargantua().0))
    for (n, s) in all {
        print(String(format: "%@: M %.3g, a %.3f, supply %.3g M☉/yr, L/L_Edd %.3g, H/R %.3f, opacity %.1f, edge %.0f M, torque %.2f, flux %.1f (on the hole %.1f)", n, s.mass, s.spin, s.supply, s.light, s.height, s.depth, s.edge, s.torque, s.flux, s.holeFlux))
        if s.supply > 0 { print(String(format: "   jets %.3g erg/s", Jet.power(supply: s.supply, a: s.spin, q: s.charge, flux: s.holeFlux))) }
        if s.hot { print(String(format: "   radio: n_e0 %.3g, β %.1f, R_high %.0f, fed %@ Eddington", s.ne0, s.beta0, s.rHigh, s.fed.first.map { String(format: "%.2g", $0) } ?? "-")) }
    }
    exit(0)
}
let shader = resource("Shaders", "metal").path
if args.contains("--mriturb") { MHDBox.turbulence(dev: MTLCreateSystemDefaultDevice()!, orbits: num("--orbits", 30)); exit(0) }
if args.contains("--mribench") { MHDBox.bench(dev: MTLCreateSystemDefaultDevice()!); exit(0) }
if args.contains("--mriticks") { MHDDisc.ticks(dev: MTLCreateSystemDefaultDevice()!); exit(0) }
if args.contains("--mridiscbench") { MHDDisc.bench(dev: MTLCreateSystemDefaultDevice()!); exit(0) }
if args.contains("--mridiscturb") { MHDDisc.turbulence(dev: MTLCreateSystemDefaultDevice()!, orbits: num("--orbits", 8)); exit(0) }
if args.contains("--mridisc") { MHDDisc.test(dev: MTLCreateSystemDefaultDevice()!); exit(0) }
if args.contains("--mritest") { MHDBox.test(dev: MTLCreateSystemDefaultDevice()!); exit(0) }   // (the 3-D gas's check: MHD3D.swift)
if args.contains("--statecheck"), let dev = MTLCreateSystemDefaultDevice() {   // (the 3-D gas's saved state: written and read back the same)
    let a = MHDDisc.forApp(dev: dev)!
    a.advance(by: (MHDDisc.warmOrbits + 0.1) * 2 * Double.pi / MHDDisc.omega(10)); a.saveState()
    let b = MHDDisc.forApp(dev: dev)!, ok = b.loadState(), N = a.n.0 * a.n.1 * a.n.2
    var diff: Float = 0; for i in 0..<N { let d = a.cells[i] - b.cells[i]; diff = max(diff, (d * d).sum()) }
    print("statecheck: saved \(a.saved), loaded \(ok), t \(a.t) vs \(b.t), warm \(b.warm), max cell difference² \(diff), file \(a.stateURL?.lastPathComponent ?? "-")")
    exit(0)
}
let renderer: Renderer
do { renderer = try Renderer(shaderPath: shader) } catch { fputs("Could not start the renderer: \(error)\n", stderr); exit(1) }

// ── stills: BlackHole --render out.png [--size 3024x1964] [--ss 2] [--dist 22] [--tilt 0.2] [--time 0] [--fall seconds] [--speed 0.5] [--slingshot seconds] [--look JSON] [--gas 0–3] [--yaw r] [--pitch r] [--wall NAME] [--evolve M] ──
/// The disc's absolute blue magnitude (KerrPhysics DiscSpectrum), worked out once for each set of what it depends on
private var mbCache: (key: [Double], value: Double)?
func blueMagnitude(_ supply: Double, _ m: Double, _ a: Double, _ q: Double, _ j: Double) -> Double {
    let key = [supply, m, a, q, j]
    if let c = mbCache, c.key == key { return c.value }
    let v = Accretion.absoluteMagnitude(supply: supply, mSun: m, a: a, q: q, j: j); mbCache = (key, v); return v
}
/// The corona's X-rays (KerrPhysics Corona): its 2–10 keV luminosity and photon index, worked out once for each set of what they depend on
// (the solve takes ~30 ms, a frame: it runs off the main thread, one at a time, and the readout shows the last finished one meanwhile;
// while a slider is dragged only the latest settings are solved)
private var coronaCache: (key: [Double], value: Corona.SED?)?
private var coronaBusy = false, coronaWanted: [Double]?
func coronaSED(_ supply: Double, _ m: Double, _ a: Double, _ q: Double, _ j: Double) -> Corona.SED? {
    let key = [supply, m, a, q, j]
    if let c = coronaCache, c.key == key { return c.value }
    coronaWanted = key
    if !coronaBusy { coronaSolveNext() }
    return coronaCache?.value
}
func coronaPrefill(_ supply: Double, _ m: Double, _ a: Double, _ q: Double, _ j: Double) {
    coronaCache = ([supply, m, a, q, j], Corona.sed(supply: supply, mSun: m, a: a, q: q, j: j))
}
private func coronaSolveNext() {
    guard let k = coronaWanted else { return }
    coronaWanted = nil; coronaBusy = true
    DispatchQueue.global(qos: .utility).async {
        let v = Corona.sed(supply: k[0], mSun: k[1], a: k[2], q: k[3], j: k[4])
        DispatchQueue.main.async { coronaCache = (k, v); coronaBusy = false; coronaSolveNext() }
    }
}
/// What the tides would do to a person 2 m tall, and the hole's Hawking temperature (KerrPhysics Observer and Kerr)
func tides(_ c: Cam, _ disc: Disc) -> String? {
    guard c.dist > disc.RH * 1.01 else { return nil }
    // the camera's chart is ingoing Kerr–Schild with t reversed or not: whichever makes its velocity a unit timelike vector
    let x = c.C, e = [c.eF, c.eB, c.eU]
    let sig = [-1.0, 1.0].min { abs(Kerr.dot(Kerr.metricS(x, a: cfg.spin, q: cfg.charge, sig: $0), c.uo, c.uo) + 1) < abs(Kerr.dot(Kerr.metricS(x, a: cfg.spin, q: cfg.charge, sig: $1), c.uo, c.uo) + 1) }!
    let ev = Kerr.sym3Eigenvalues(Kerr.tidalTensorS(x, u: c.uo, e: e, a: cfg.spin, q: cfg.charge, sig: sig))
    guard ev.x.isFinite, ev.z.isFinite else { return nil }
    let rg = 1476.625 * cfg.mass, g = max(abs(ev.x), abs(ev.z)) * 2.0 * 2.997_924_58e8 * 2.997_924_58e8 / (rg * rg) / 9.81   // (per M² → per s², over 2 m, in g)
    let th = Kerr.hawkingKelvin(a: cfg.spin, q: cfg.charge, massSolar: cfg.mass)
    let tide = g < 1e-6 ? String(format: "tides %.1e g head to foot", g) : g < 1000 ? String(format: "tides %.3g g head to foot", g) : String(format: "tides %.2g g: spaghettified", g)
    var s = tide + String(format: "   Hawking temperature %.1e K", th)
    if let st = disc.state {   // what the gas supply has made of the flow (KerrPhysics Accretion)
        s += String(format: "\nFed %.2g Suns a year (%.2g of Eddington's rate): shines %.2g× the Eddington limit, %.3g×10⁴⁵ erg/s, %.2g%% efficient", cfg.supply, st.mdot, st.eddington, st.luminosity / 1e45, 100 * st.efficiency)
        s += st.thinDisc ? (st.hotFlow ? String(format: "   thin disc from %.0f M, hot flow inside", st.truncation) : "   thin disc to the innermost stable orbit") : "   hot flow only, no thin disc"
        let sg = Settings.selfGravity(cfg.supply, cfg.mass, cfg.spin, cfg.charge)
        if st.thinDisc && sg.isFinite { s += String(format: "; self-gravitating (Toomre Q < 1) beyond %.0f M", sg) }
        let mb = blueMagnitude(cfg.supply, cfg.mass, cfg.spin, cfg.charge, cfg.torque)
        if st.thinDisc && mb < 0 { s += String(format: "\nIts disc alone, seen from 10 parsecs: absolute magnitude %.1f at 4400 Å (AB)", mb) }
        if let x = coronaSED(cfg.supply, cfg.mass, cfg.spin, cfg.charge, cfg.torque) { s += String(format: "   corona: L(2–10 keV) %.2g erg/s, Γ = %.2f", x.l2to10, x.gamma) }
        if let ph = Wind.photosphere(supply: cfg.supply, mSun: cfg.mass, rIn: Kerr.isco(a: cfg.spin, q: cfg.charge), hr: cfg.height, luminosity: st.luminosity) {
            s += String(format: "\nPast Eddington's rate it blows a wind from inside %.0f M, opaque out to %.0f M: its photosphere, %.0f K, hides the disc but down the funnel (not drawn)", Wind.spherization(supply: cfg.supply, mSun: cfg.mass), ph.r, ph.T)
        }
        let hf = cfg.holeFlux, pj = Jet.power(supply: cfg.supply, a: cfg.spin, q: cfg.charge, flux: hf)
        if cfg.flux > 0.5 { s += String(format: "\nFlux on the hole φ = %.1f, of the %.0f the gas carries%@", hf, cfg.flux, hf >= Jet.madFlux ? ": as much as it can hold" : hf < 0.5 * cfg.flux ? " (a thin disc drags little in)" : "") }
        if pj > 0 { s += String(format: "\nJets %.3g×10⁴⁵ erg/s (%.0f%% of Ṁc², %.2g× the disc's light)", pj / 1e45, 100 * Jet.efficiency(a: cfg.spin, q: cfg.charge, flux: hf), pj / st.luminosity) }
        else if cfg.flux > 0.5 && abs(cfg.spin) < 1e-3 { s += "\nNo jets: the hole doesn't spin" }
    }
    return s
}
func renderStill(_ path: String) -> Never {
    prefs.gas = min(max(Int(num("--gas", Double(prefs.gas))), 0), 3)
    let sz = (opt("--size") ?? "3024x1964").split(separator: "x").compactMap { Int($0) }
    guard sz.count == 2, sz[0] > 0, sz[1] > 0 else { fputs("--size wants WIDTHxHEIGHT\n", stderr); exit(1) }
    let ss = max(1, Int(num("--ss", 2))), W = sz[0] * ss, H = sz[1] * ss
    guard max(W, H) <= 16384 else { fputs("too big: size × ss must stay within 16384\n", stderr); exit(1) }
    var fl = wallStill?.flight ?? Flight(dist: num("--dist", Cfg.START), tilt: num("--tilt", Cfg.START_TILT))
    if let f = presetFlight, opt("--dist") == nil { fl = f }   // (--dist, --tilt: a preset seen from elsewhere)
    let fall = num("--fall", 0)
    if fall > 0 { var k = Input(); k.fall = true; for _ in 0..<Int(fall * 60) { fl.step(1 / 60, k, renderer.disc) } }
    if let lim = opt("--slingpath").flatMap(Double.init) {   // --slingpath seconds: where the slingshot goes, each second (r, height, crossing the plane)
        var f = Flight.slingshot(renderer.disc), lastZ = f.P.z
        print(String(format: "start r %.0f  z %.0f  edge %.0f", rKS(f.P), f.P.z, cfg.edge))
        let fps = num("--fps", 60), every = Int(fps.rounded())
        var rMin = 1e9
        for i in 1...Int(lim * fps) {
            f.step(1 / fps, Input(), renderer.disc); rMin = min(rMin, rKS(f.P))
            if f.mode == .free { print(String(format: "%.1f s: out at r %.0f, handed over (closest %.2f M)", Double(i) / fps, length(f.P), rMin)); break }
            if (f.P.z > 0) != (lastZ > 0) { print(String(format: "%.2f s: crosses the plane at r %.1f", Double(i) / fps, rKS(f.P))) }
            lastZ = f.P.z
            if i % every == 0 { print(String(format: "%.0f s: r %.1f  z %.1f", Double(i) / fps, rKS(f.P), f.P.z)) }
        }
        exit(0)
    }
    let sling = num("--slingshot", 0)
    if sling > 0 { fl = Flight.slingshot(renderer.disc); for _ in 0..<Int(sling * 60) { fl.step(1 / 60, Input(), renderer.disc) }; renderer.bars = 1 }
    fl.yaw += num("--yaw", 0); fl.pitch += num("--pitch", 0)   // (turned from where the camera looks by itself, radians)
    if fl.mode == .free { fl.beta = num("--speed", 0) * D3(cos(fl.pitch) * cos(fl.yaw), cos(fl.pitch) * sin(fl.yaw), sin(fl.pitch)) }
    // --windtest: a weak field, A = ε cos 2φ (purely radial, B_φ = 0), wound up by the shear with nothing else going on: no dynamo,
    // stirring, viscosity or resistivity. Frozen in, A(r, φ, t) = A₀(φ − Ω(r) t) exactly, so rms B_φ / rms B_r = |r dΩ/dr| t.
    let wind = args.contains("--windtest")
    if wind {
        cfg.magnet = -1; cfg.stir = 0; cfg.alpha = 0; cfg.resist = 0
        let f = renderer.flow, Wf = FlowGrid.W, Hf = FlowGrid.H
        f.seed(renderer.disc); f.dirty = false; f.debt = 0
        var px = [Float](repeating: 0, count: Wf * Hf * 4)
        f.now.getBytes(&px, bytesPerRow: Wf * 16, from: MTLRegionMake2D(0, 0, Wf, Hf), mipmapLevel: 0)
        for j in 0..<Hf { for i in 0..<Wf { px[(j * Wf + i) * 4 + 3] = Float(1e-6 * cos(2 * 2 * Double.pi * (Double(i) + 0.5) / Double(Wf))) } }
        f.now.replace(region: MTLRegionMake2D(0, 0, Wf, Hf), mipmapLevel: 0, withBytes: px, bytesPerRow: Wf * 16)
    }
    // --quiet: nothing put into the flow but 10⁻³ noise at the start (no stirring, no field loops): whatever eddies there are, it made
    if let b = opt("--bump")?.split(separator: ",").compactMap({ Double($0) }), b.count == 3 { FlowGrid.bump = (b[0], b[1], b[2]); renderer.flow.dirty = true }
    if args.contains("--quiet") { cfg.stir = 0; cfg.magnet = cfg.magnet > 0 ? -1 : 0; FlowGrid.seedNoise = 1e-3; renderer.flow.dirty = true }
    if args.contains("--untiled") { Renderer.tiled = false }
    if cfg.deep {   // --deep N: the 3-D gas, N orbits at r = 10 M before the picture (4 by default: turbulent by 2–3)
        if let disc = MHDDisc.forApp(dev: renderer.dev, thick: cfg.hot) {
            // (from the warmed-up ring the app keeps, if there is one: the same ring, from the same seed, so only the moment of its
            // turbulence differs; 14 s of a still's start-up was the ring's first 4 orbits. Saved once past its warm-up if not)
            let orbits = num("--deep", 4), t0 = Date(), target = orbits * 2 * Double.pi / MHDDisc.omega(10)
            disc.loadState()
            if disc.t < target { disc.advance(by: target - disc.t) }
            if disc.warm { disc.saveState() }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: disc.n.0, height: disc.n.1 * 4, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
            renderer.deepMap = renderer.dev.makeTexture(descriptor: d)
            d.pixelFormat = .rgba16Float; d.width = 2 * disc.n.0; renderer.deepField = renderer.dev.makeTexture(descriptor: d)
            disc.tick(budget: 0, map: renderer.deepMap, fieldMap: renderer.deepField)
            while disc.inFlight { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            disc.inFlight = true   // (held: the picture keeps this map, no more steps)
            renderer.deep = disc
            print(String(format: "3-D gas: %.0f orbits at r = 10 in %.1f s", orbits, Date().timeIntervalSince(t0)))
        }
    }
    do {   // --evolve M: how long the gas has flowed before the picture (12 M by default, enough to stir it up), in GPU-sized chunks
        let want = max(12, num("--evolve", 12)), pso = renderer.flowPSO, every = num("--vortices", 0), often = num("--track", 0)   // --track M: follow the eddies, a census every M
        var next = every, nextTrack = often
        let tracker = VortexTracker()
        let t0 = Date()
        while renderer.flow.time < want - 1e-6 {
            renderer.flow.debt = min(want - renderer.flow.time, every > 0 ? min(4, next - renderer.flow.time) : 4, often > 0 ? nextTrack - renderer.flow.time : 20)
            let cb = renderer.queue.makeCommandBuffer()!; renderer.flow.step(cb, to: 0, renderer.disc, pso, shift: renderer.shiftPSO, noise: renderer.flowNoise, rate: args.contains("--boundstep") ? nil : renderer.ratePSO); renderer.measureFlow(cb); cb.commit(); cb.waitUntilCompleted()
            renderer.noteInflow()
            if often > 0 && renderer.flow.time >= nextTrack - 1e-6 {
                let ff = FlowField(renderer.flow, renderer.disc); tracker.update(ff, ff.census(), time: renderer.flow.time); nextTrack += often
            }
            if every > 0 && renderer.flow.time >= next - 1e-6 {   // --vortices M: the eddy census every M
                let ff = FlowField(renderer.flow, renderer.disc)
                print(ff.report(time: renderer.flow.time)); next += every
                if often > 0 { print(tracker.report()) }
                if let r0 = opt("--modes").flatMap(Double.init) { print("   modes at r \(r0): " + ff.modes(at: r0).enumerated().map { String(format: "m%d %.2e", $0.offset + 1, $0.element) }.joined(separator: "  ")) }
            }
        }
        if every > 0 || args.contains("--flowbench") { print(String(format: "(%.0f M of flow in %.1f s: %d steps, %.3f GPU ms a step, mean dt %.4f M)", renderer.flow.time, Date().timeIntervalSince(t0), renderer.flow.steps, renderer.flow.gpuMs / Double(max(renderer.flow.steps, 1)), renderer.flow.time / Double(max(renderer.flow.steps, 1)))) }
        if args.contains("--inflow") {   // the gas reaching the hole, as it varied (what powers the corona's flicker)
            let m = renderer.inflowMean, xs = renderer.inflow.filter { $0.t > renderer.flow.time - 600 }.map { $0.mdot / max(m, 1e-30) }
            let rms = (xs.map { ($0 - 1) * ($0 - 1) }.reduce(0, +) / Double(max(xs.count, 1))).squareRoot()
            print(String(format: "inflow at the inner edge: mean %.3g, rms %.0f%% over the last 600 M (%d samples)", m, 100 * rms, xs.count))
            print("  every ~10 M:", stride(from: 0, to: xs.count, by: max(1, xs.count / 60)).map { String(format: "%.2f", xs[$0]) }.joined(separator: " "))
        }
        if args.contains("--profile") { print(FlowField(renderer.flow, renderer.disc).profile()) }
        if cfg.ringEddies { renderer.countEddiesNow(); print("eddies:", renderer.eddies) }
        if let m = opt("--vortmap") { FlowField(renderer.flow, renderer.disc).map(m) }
    }
    let cam = fl.camera()
    var u = renderer.uniforms(cam, time: num("--time", 0) * cfg.speed, refWidth: num("--ref", Double(sz[0])))
    let cache = RayCache(renderer.dev, pixels: W * H); cache.w = W; cache.h = H
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
    d.usage = [.renderTarget]; d.storageMode = .shared
    let tex = renderer.dev.makeTexture(descriptor: d)!
    var traceMs = 1e9, shadeMs = 1e9, bakeMs = 1e9
    if args.contains("--bench") {   // the disc's map is made every frame: time it at a few moments (the picture is of --time)
        for i in 1...6 {
            let cb = renderer.queue.makeCommandBuffer()!
            renderer.bake(cb, renderer.uniforms(cam, time: (num("--time", 0) + 0.37 * Double(i)) * cfg.speed, refWidth: num("--ref", Double(sz[0]))))
            cb.commit(); cb.waitUntilCompleted(); bakeMs = min(bakeMs, (cb.gpuEndTime - cb.gpuStartTime) * 1e3)
        }
    }
    for pass in 0..<(args.contains("--bench") ? 12 : 2) {   // (the first pass meters the exposure)
        var t = 0.0
        do {   // --stale M: the gas map made M of disc time earlier, as the app's every-other-frame maps are (to check the rays allow for it)
            let cb = renderer.queue.makeCommandBuffer()!, st = num("--stale", 0)
            if st > 0 { renderer.bake(cb, renderer.uniforms(cam, time: num("--time", 0) * cfg.speed - st, refWidth: num("--ref", Double(sz[0])))); u.stale.x = Float(st) } else { renderer.bake(cb, u) }
            cb.commit(); cb.waitUntilCompleted()
        }
        var wanted: MTLBuffer!
        repeat {
            t = 0
            for y in stride(from: 0, to: H, by: 1024) {   // in strips, so a huge still can't trip the GPU watchdog
                let cb = renderer.queue.makeCommandBuffer()!
                wanted = renderer.trace(cb, u, into: cache, rows: y..<min(y + 1024, H))
                cb.commit(); cb.waitUntilCompleted(); t += cb.gpuEndTime - cb.gpuStartTime
            }
            if pass == 0 && args.contains("--rooms") { print("overflow pieces wanted:", wanted.contents().load(as: UInt32.self), "room:", cache.room, "pixels:", W * H) }
        } while cache.grow(wanted.contents().load(as: UInt32.self))
        traceMs = min(traceMs, t * 1e3)
        let p = MTLRenderPassDescriptor(), frames = args.contains("--bench") ? 2 : 1
        p.colorAttachments[0].texture = tex; p.colorAttachments[0].loadAction = .dontCare; p.colorAttachments[0].storeAction = .store
        var sums: MTLBuffer!, error: Error?
        for _ in 0..<frames {
            let cb = renderer.queue.makeCommandBuffer()!
            sums = renderer.shade(cb, u, cache, canvas: (W, H), samples: num("--samples", 20), newSky: true, to: p)
            cb.commit(); cb.waitUntilCompleted(); shadeMs = min(shadeMs, (cb.gpuEndTime - cb.gpuStartTime) * 1e3); error = error ?? cb.error
        }
        if cfg.hot { renderer.noteRadio(sums) }
        if pass == 0 { renderer.expose(renderer.reading(sums), dt: 0); u = renderer.uniforms(cam, time: num("--time", 0) * cfg.speed, refWidth: num("--ref", Double(sz[0]))) }
        if let e = error { fputs("GPU error: \(e)\n", stderr); exit(1) }
    }
    // --lightcurve N,dt (with --deep, the radio view and --preset): the 230 GHz flux as the 3-D gas keeps evolving, N more pictures
    // dt ring orbits (at R = 10) apart. The ring's time is the real one scaled by the radius mapping (R = 6 r/r_isco: t ∝ (r_isco/6)^1.5).
    // M₃: σ/μ of the flux within windows of 530 M (3 h of Sgr A*), averaged (Wielgus et al. 2022; Sgr A* 2017: 0.03–0.05)
    if let lc = opt("--lightcurve")?.split(separator: ",").compactMap({ Double($0) }), lc.count == 2, cfg.hot, let disc = renderer.deep,
       let n = opt("--preset"), let src = Sources.all.first(where: { $0.name == n }) {
        func flux() -> Double {
            let h = renderer.hdr!, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: h.pixelFormat, width: h.width, height: h.height, mipmapped: false)
            d.storageMode = .shared
            let s = renderer.dev.makeTexture(descriptor: d)!, cb = renderer.queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
            b.copy(from: h, to: s); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            var px = [Float16](repeating: 0, count: h.width * h.height * 4)
            s.getBytes(&px, bytesPerRow: h.width * 8, from: MTLRegionMake2D(0, 0, h.width, h.height), mipmapLevel: 0)
            var tb = 0.0; for i in 0..<(h.width * h.height) { let v = Double(px[i * 4]); if v.isFinite { tb += v } }
            let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12, pix = cfg.fov * Double.pi / 180 * cam.dist / Double(h.width) * tg
            return 2 * 1.380_649e-16 * cfg.nu * cfg.nu / (2.997_924_58e10 * 2.997_924_58e10) * tb * 1e9 * pix * pix / 1e-23
        }
        // (real M per ring M: the Kerr orbit at the radius R = 10 is laid on, r = 10 r_isco/6, P = 2π(r^1.5 + a), over the ring's own there)
        let orbit = 2 * Double.pi / MHDDisc.omega(10), r10 = 10 * renderer.disc.RIN / 6, scale = 2 * Double.pi * (pow(r10, 1.5) + cfg.spin) / orbit
        var ts = [0.0], fs = [flux()]
        for k in 1...Int(lc[0]) {
            disc.inFlight = false; disc.advance(by: lc[1] * orbit)
            disc.tick(budget: 0, map: renderer.deepMap, fieldMap: renderer.deepField)
            while disc.inFlight { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            disc.inFlight = true
            let cb = renderer.queue.makeCommandBuffer()!; renderer.bake(cb, u); cb.commit(); cb.waitUntilCompleted()
            for y in stride(from: 0, to: H, by: 1024) { let cb = renderer.queue.makeCommandBuffer()!; _ = renderer.trace(cb, u, into: cache, rows: y..<min(y + 1024, H)); cb.commit(); cb.waitUntilCompleted() }
            let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = tex; p.colorAttachments[0].loadAction = .dontCare; p.colorAttachments[0].storeAction = .store
            let cb2 = renderer.queue.makeCommandBuffer()!; _ = renderer.shade(cb2, u, cache, canvas: (W, H), samples: num("--samples", 20), newSky: true, to: p); cb2.commit(); cb2.waitUntilCompleted()
            ts.append(Double(k) * lc[1] * orbit * scale); fs.append(flux())
        }
        print("lightcurve (t real M, flux Jy):", zip(ts, fs).map { String(format: "%.0f %.3f", $0, $1) }.joined(separator: ", "))
        let mu = fs.reduce(0, +) / Double(fs.count), sd = (fs.map { ($0 - mu) * ($0 - mu) }.reduce(0, +) / Double(fs.count)).squareRoot()
        var m3s = [Double](); var i0 = 0
        while i0 < ts.count {
            var i1 = i0; while i1 + 1 < ts.count && ts[i1 + 1] - ts[i0] <= 530 { i1 += 1 }
            if i1 - i0 >= 3 { let w = Array(fs[i0...i1]), m = w.reduce(0, +) / Double(w.count); m3s.append((w.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(w.count)).squareRoot() / m) }
            i0 = i1 + 1
        }
        print(String(format: "lightcurve: %.0f M real (%.3f real M per ring M), mean %.3f Jy, σ/μ %.3f overall; M3 (530 M windows) %@ (Sgr A* 2017: 0.03–0.05)",
                     ts.last!, scale, mu, sd / mu, m3s.isEmpty ? "n/a" : m3s.map { String(format: "%.3f", $0) }.joined(separator: " ")))
    }
    if args.contains("--flowstats") {   // the fluid grid's over-density Σ/Σ₀ by radius: how much structure the flow has grown
        let t = renderer.flow.now, W = FlowGrid.W, H = FlowGrid.H; var px = [Float](repeating: 0, count: W * H * 4)
        t.getBytes(&px, bytesPerRow: W * 16, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        let g = FlowGrid.grid(renderer.disc)
        for j in stride(from: 0, to: H, by: 32) {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), s0 = pow(max(r, g.rmin) / renderer.disc.RIN, -0.5)
            var m = 0.0, v = 0.0, lo = 1e9, hi = -1e9, vr = 0.0
            for i in 0..<W { let o = (j * W + i) * 4, x = Double(px[o]) / s0; m += x; v += x * x; lo = min(lo, x); hi = max(hi, x); vr += Double(px[o + 1] / px[o]) }
            m /= Double(W); print(String(format: "r %6.2f  mean %.3f  rms %.3f  min %.3f  max %.3f  v_r %+.4f", r, m, sqrt(max(v / Double(W) - m * m, 0)), lo, hi, vr / Double(W)))
        }
        // the field: from the vector potential in the fourth channel, as the shader works it out
        let d = renderer.disc, dphi = 2 * Double.pi / Double(W), cs0 = max(cfg.height, 0.05)
        func A(_ i: Int, _ j: Int) -> Double { Double(px[(min(max(j, 0), H - 1) * W + (i + W) % W) * 4 + 3]) }
        func grav(_ r: Double) -> Double { FlowGrid.gravity(r, rh: d.RH, beta: g.beta, spin: cfg.spin, epi: cfg.epicycles) }
        print("  r      β (gas/field)   α_Maxwell   α_Reynolds   B_φ/B_r (rms)")
        for j in stride(from: 16, to: H - 16, by: 32) {
            let r = g.rmin * exp((Double(j) + 0.5) * g.dl), vk = sqrt(r * grav(r)), cs = cs0 * vk
            var pg = 0.0, pb = 0.0, mx = 0.0, rey = 0.0, br2 = 0.0, bp2 = 0.0, vpm = 0.0, sm = 0.0
            for i in 0..<W { let o = (j * W + i) * 4; vpm += Double(px[o + 2] / px[o]) / r; sm += Double(px[o]) }
            vpm /= Double(W)
            for i in 0..<W {
                let o = (j * W + i) * 4, sig = Double(px[o]), vr = Double(px[o + 1]) / sig, vp = Double(px[o + 2]) / (sig * r)
                let br = (A(i + 1, j) - A(i - 1, j)) / (2 * r * dphi), bp = -(A(i, j + 1) - A(i, j - 1)) / (2 * r * g.dl)
                pg += sig * cs * cs; pb += 0.5 * (br * br + bp * bp); mx -= br * bp; rey += sig * vr * (vp - vpm); br2 += br * br; bp2 += bp * bp
            }
            print(String(format: "%6.2f   %10.3g   %10.3g   %10.3g   %8.2f", r, pb > 0 ? pg / pb : .infinity, mx / pg, rey / pg, sqrt(bp2 / max(br2, 1e-300))))
        }
        if wind {   // the measured winding against |r dΩ/dr| t, Ω from the gas's own mean orbit
            print("  r     B_φ/B_r measured   |r dΩ/dr| t")
            func om(_ j: Int) -> Double { let r = g.rmin * exp((Double(j) + 0.5) * g.dl); var m = 0.0; for i in 0..<W { let o = (j * W + i) * 4; m += Double(px[o + 2] / px[o]) / (r * r) }; return m / Double(W) }
            for j in stride(from: 96, to: H - 40, by: 32) {
                let r = g.rmin * exp((Double(j) + 0.5) * g.dl)
                var br2 = 0.0, bp2 = 0.0
                for i in 0..<W { let br = (A(i + 1, j) - A(i - 1, j)) / (2 * r * dphi), bp = -(A(i, j + 1) - A(i, j - 1)) / (2 * r * g.dl); br2 += br * br; bp2 += bp * bp }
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
            for i in 0..<W { let o = (j * W + i) * 4, sig = Double(px[o]); s += sig; mr += Double(px[o + 1]); mp += Double(px[o + 2]) / r }
            mr /= s; mp /= s
            var dr = 0.0, dp = 0.0
            for i in 0..<W { let o = (j * W + i) * 4, sig = Double(px[o]), vr = Double(px[o + 1]) / sig, vp = Double(px[o + 2]) / (sig * r); dr += sig * (vr - mr) * (vr - mr); dp += sig * (vp - mp) * (vp - mp) }
            dr = (dr / s).squareRoot(); dp = (dp / s).squareRoot()
            var xp = 0.0, xr = 0.0
            for i in 0..<W { let o = (j * W + i) * 4, sig = Double(px[o]); xp = max(xp, abs(Double(px[o + 2]) / (sig * r) - mp)); xr = max(xr, abs(Double(px[o + 1]) / sig - mr)) }
            print(String(format: "%6.2f   %10.4f   %10.4f      (%.2f, %.2f)   most %.4f %.4f", r, dp / mp, dr / mp, dp / cs, dr / cs, xp / mp, xr / mp))
        }
        print("flow time", renderer.flow.time)
    }
    if args.contains("--rates") {   // which rings set the gas's step length (flowRate, 1/M)
        let g = FlowGrid.grid(renderer.disc), p = renderer.flow.rates.contents().bindMemory(to: Float.self, capacity: FlowGrid.H)
        let top = (0..<FlowGrid.H).max { p[$0] < p[$1] }!
        print(String(format: "inner rings split at %d, stepping %d× as often", renderer.flow.split.j, renderer.flow.split.k)); print(String(format: "fastest ring %d (r %.2f M): %.1f /M   isco %.2f", top, g.rmin * exp((Double(top) + 0.5) * g.dl), p[top], renderer.disc.RIN))
        for j in [0, 5, 10, 20, 30, 45, 60, 100, 200, 300] { print(String(format: "  r %6.2f  %.1f", g.rmin * exp((Double(j) + 0.5) * g.dl), p[j])) }
    }
    if let n = opt("--shadebench").flatMap(Int.init) {   // shading alone, n frames in a row: median and quartiles (steadier than one min)
        let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = tex; p.colorAttachments[0].loadAction = .dontCare; p.colorAttachments[0].storeAction = .store
        var ts: [Double] = []
        for _ in 0..<n {
            let cb = renderer.queue.makeCommandBuffer()!
            _ = renderer.shade(cb, u, cache, canvas: (W, H), samples: num("--samples", 20), newSky: false, to: p)
            cb.commit(); cb.waitUntilCompleted(); ts.append((cb.gpuEndTime - cb.gpuStartTime) * 1e3)
        }
        ts.sort(); print(String(format: "shadebench: median %.2f ms  (quartiles %.2f–%.2f, min %.2f) over %d frames", ts[n / 2], ts[n / 4], ts[3 * n / 4], ts[0], n))
    }
    if args.contains("--flux"), cfg.hot, let n = opt("--preset"), let src = Sources.all.first(where: { $0.name == n }), let h = renderer.hdr {
        // the radio picture's total flux, S = Σ (2kν²/c²) T_b dΩ (T_b as the EHT defines it, Rayleigh–Jeans), at the source's distance
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: h.pixelFormat, width: h.width, height: h.height, mipmapped: false)
        d.storageMode = .shared
        let s = renderer.dev.makeTexture(descriptor: d)!, cb = renderer.queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
        b.copy(from: h, to: s); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        var px = [Float16](repeating: 0, count: h.width * h.height * 4)
        s.getBytes(&px, bytesPerRow: h.width * 8, from: MTLRegionMake2D(0, 0, h.width, h.height), mipmapLevel: 0)
        var tb = 0.0, peak = 0.0
        for i in 0..<(h.width * h.height) { let v = Double(px[i * 4]); if v.isFinite { tb += v; peak = max(peak, v) } }
        let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12   // rad per M
        let pix = cfg.fov * Double.pi / 180 * cam.dist / Double(h.width) * tg                       // rad per pixel, at the source
        let jy = 2 * 1.380_649e-16 * cfg.nu * cfg.nu / (2.997_924_58e10 * 2.997_924_58e10) * tb * 1e9 * pix * pix / 1e-23
        print(String(format: "flux at %.0f GHz: %.3g Jy  (peak T_b %.3g×10⁹ K, n_e0 %.3g, R_high %.0f)", cfg.nu / 1e9, jy, peak, cfg.ne0, cfg.rHigh))
        do {   // (the readout's, from reduce's mean T_b: should agree)
            let w = cfg.fov * Double.pi / 180 * cam.dist * Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12
            let k: Double = 2 * 1.380_649e-16 * cfg.nu * cfg.nu / (2.997_924_58e10 * 2.997_924_58e10), sr: Double = w * w * renderer.radioAspect
            print(String(format: "readout's flux: %.3g Jy", k * renderer.meanTb * 1e9 * sr / 1e-23))
        }
    }
    if args.contains("--sed"), cfg.hot, let n = opt("--preset"), let src = Sources.all.first(where: { $0.name == n }) {
        // the hot flow's broadband spectrum (KerrPhysics Comptonization): thermal synchrotron and bremsstrahlung, Comptonized by the
        // same electrons, from the radio view's own plasma (the preset's, with --ne0/--rhigh/--jet applied), angle-averaged, flat space
        let d = renderer.disc
        var flow = Comptonization.HotFlow(ne0: cfg.ne0, h: cfg.hotH, beta0: cfg.beta0, rHigh: cfg.rHigh, rLow: 1, a: cfg.spin, q: cfg.charge,
                                          jet: cfg.supply > 0 ? 0 : cfg.jet * Synchrotron.bzPower(a: cfg.spin, q: cfg.charge),
                                          hotOut: d.state.map { $0.hotFlow || !$0.thinDisc ? d.RTR : 0 } ?? 1e9,
                                          rMax: ProcessInfo.processInfo.environment["BH_HOTRMAX"].flatMap(Double.init) ?? 60, mSun: cfg.hotMass)
        // --kappa [--kappa-eps ε] [--kappa-rinj r] [--kappa-where all|jet]: κ electrons (Comptonization.Kappa) where 3 < κ ≤ 8
        let kap = args.contains("--kappa") || opt("--kappa-eps") != nil
        if kap { flow.kappa = Comptonization.KappaModel(eps: num("--kappa-eps", 0), rInj: num("--kappa-rinj", 10), jetOnly: opt("--kappa-where") == "jet") }
        var o = Comptonization.Options()
        if let v = opt("--sedgrid") { let p = v.split(separator: ",").compactMap { Int($0) }; if p.count == 3 { (o.nR, o.nTh, o.nDir) = (p[0], p[1], p[2]) } }   // (nR,nTh,nDir)
        if let v = opt("--sedpackets").flatMap(Int.init) { o.packets = v }
        if let v = opt("--sedseed").flatMap(UInt64.init) { o.seed = v }
        o.inclination = src.incl.v
        let t0 = Date(), sp = Comptonization.spectrum(flow.medium, o)
        let D = src.distance.v * Sources.parsec, area = 4 * Double.pi * D * D, kev = 1.602_176_634e-9 / Synchrotron.h, tot = sp.total
        print(String(format: "SED of %@'s hot flow (n_e0 %.3g, R_high %.0f, β₀ %.3g, H/r %.2f, jet %.3g, r ≤ %.0f M): midplane τ_es %.2e  (%.1f s)",
                     src.name, cfg.ne0, cfg.rHigh, cfg.beta0, cfg.hotH, flow.jet, flow.rMax, flow.midplaneTau, Date().timeIntervalSince(t0)))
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
                let c0 = flow.cell(SIMD3(r, 0, 0)), rh = Kerr.horizon(a: cfg.spin, q: cfg.charge), rw = 1.6 * rh * (1 + r / rh).squareRoot()
                let c1 = flow.cell(SIMD3(rw, 0, r))
                print(String(format: "      %5.1f        %5.2f %8.3g %8.3g     %5.2f %8.3g %8.3g", r, c0.k0, c0.w0, c0.th0, c1.k1, c1.w1, c1.n1 > 0 ? c1.th1 : 0))
            }
        }
    }
    if args.contains("--polstats"), cfg.hot, let n = opt("--preset"), let src = Sources.all.first(where: { $0.name == n }), let h = renderer.hdr {
        // linear polarisation as the EHT measures it (EHT Collaboration 2021, Paper VII): net |m| = |ΣQ + iΣU|/ΣI, and the image average
        // ⟨|m|⟩ = Σ|P|/ΣI, the latter also after blurring to 20 µas (their 2017 M87*: |m_net| 1–3.7%, ⟨|m|⟩ 5.7–10.7%)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: h.pixelFormat, width: h.width, height: h.height, mipmapped: false)
        d.storageMode = .shared
        let s = renderer.dev.makeTexture(descriptor: d)!, cb = renderer.queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
        b.copy(from: h, to: s); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        let w = h.width, hh = h.height
        var px = [Float16](repeating: 0, count: w * hh * 4)
        s.getBytes(&px, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, hh), mipmapLevel: 0)
        var I = [Double](repeating: 0, count: w * hh), Q = I, U = I
        for i in 0..<(w * hh) { let a = Double(px[4 * i]), q = Double(px[4 * i + 1]), u = Double(px[4 * i + 2]); if a.isFinite && q.isFinite && u.isFinite { I[i] = a; Q[i] = q; U[i] = u } }
        func stats(_ I: [Double], _ Q: [Double], _ U: [Double]) -> (Double, Double) {
            let si = I.reduce(0, +), sq = Q.reduce(0, +), su = U.reduce(0, +)
            let sp: Double = zip(Q, U).map { (q: Double, u: Double) -> Double in (q * q + u * u).squareRoot() }.reduce(0, +)
            return ((sq * sq + su * su).squareRoot() / max(si, 1e-30), sp / max(si, 1e-30))
        }
        let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v)   // µas per M
        let pixUas = cfg.fov * Double.pi / 180 * cam.dist / Double(w) * tg, sig = 20 / 2.3548 / pixUas   // (FWHM 20 µas, in pixels)
        let rad = Int((3 * sig).rounded(.up)), ker = (-rad...rad).map { exp(-0.5 * Double($0 * $0) / (sig * sig)) }, ks = ker.reduce(0, +)
        func blur(_ a: [Double]) -> [Double] {
            var t = [Double](repeating: 0, count: w * hh), o = t
            for y in 0..<hh { for x in 0..<w { var v = 0.0; for k in -rad...rad { let xx = x + k; if xx >= 0 && xx < w { v += ker[k + rad] * a[y * w + xx] } }; t[y * w + x] = v / ks } }
            for y in 0..<hh { for x in 0..<w { var v = 0.0; for k in -rad...rad { let yy = y + k; if yy >= 0 && yy < hh { v += ker[k + rad] * t[yy * w + x] } }; o[y * w + x] = v / ks } }
            return o
        }
        if ProcessInfo.processInfo.environment["BH_HOTCOUNT"] != nil {
            let n = Double(w * hh), on = I.filter { $0 > 0 }.count
            print(String(format: "hotcount: steps %.1f, hot() calls %.1f, entries %.2f a ray (mean over %d px)", I.reduce(0, +) / n, Q.reduce(0, +) / n, U.reduce(0, +) / n, on))
        }
        let (n0, m0) = stats(I, Q, U), bI = blur(I), bQ = blur(Q), bU = blur(U), (n1, m1) = stats(bI, bQ, bU)
        // β₂ (Palumbo, Wong & Prather 2020): the polarisation's m = 2 Fourier mode round the ring, Σ P e^{−2iφ} / Σ I, within 40 µas of
        // the hole, from the 20 µas image. Its phase is unchanged by turning the picture; a mirror flips its sign. χ and φ are both taken
        // anticlockwise from the screen's x axis (the ticks' convention): on the sky both are from north through east, each 90° on,
        // and the shifts cancel in P e^{−2iφ}. EHT 2021 Paper VIII, M87* 2017: |β₂| 0.04–0.07, arg β₂ −163° to −129°, for a flow
        // turning clockwise on the sky; one turning anticlockwise, as from above its spin axis, gives the mirror, +129° to +163°
        var br = 0.0, bi = 0.0, si = 0.0
        let rmax = 40 / pixUas, cx = Double(w) / 2, cy = Double(hh) / 2
        for y in 0..<hh { for x in 0..<w {
            let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), rho = (dx * dx + dy * dy).squareRoot(); guard rho <= rmax else { continue }
            let i = y * w + x, ph = atan2(dy, dx), c = cos(2 * ph), sn = sin(2 * ph)
            br += bQ[i] * c + bU[i] * sn; bi += bU[i] * c - bQ[i] * sn; si += bI[i]
        } }
        let b2 = (br * br + bi * bi).squareRoot() / max(si, 1e-30), b2arg = atan2(bi, br) * 180 / Double.pi
        print(String(format: "beta2: |β₂| %.3f, arg β₂ %+.0f° (EHT 2017 M87*: 0.04–0.07, −163° to −129° clockwise on the sky; +129° to +163° mirrored)", b2, b2arg))
        do {   // the ring's diameter: twice the radius where the 20 µas image, averaged round the hole, peaks (in 0.5 µas bins, to 60 µas);
               // EHT: M87* 42 ± 3 µas (2019 Paper VI), Sgr A* 51.8 ± 2.3 µas (2022 Paper IV)
            let nb = 120; var sum = [Double](repeating: 0, count: nb), cnt = sum
            for y in 0..<hh { for x in 0..<w {
                let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), ru = (dx * dx + dy * dy).squareRoot() * pixUas, b = Int(ru / 0.5)
                if b < nb { sum[b] += bI[y * w + x]; cnt[b] += 1 }
            } }
            // the diameter from the image itself (the photon ring and the emission at it), and the central dip at 20 µas: its depth as
            // f_c, the 20 µas image's brightness at the centre over that at the ring's radius (EHT 2019 Paper VI: M87* f_c < 0.1)
            var rawS = [Double](repeating: 0, count: nb)
            for y in 0..<hh { for x in 0..<w { let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), b = Int((dx * dx + dy * dy).squareRoot() * pixUas / 0.5); if b < nb { rawS[b] += I[y * w + x] } } }
            let rawP = (0..<nb).map { cnt[$0] > 0 ? rawS[$0] / cnt[$0] : 0 }, kr = (4..<nb).max { rawP[$0] < rawP[$1] }!
            let blurP = (0..<nb).map { cnt[$0] > 0 ? sum[$0] / cnt[$0] : 0 }, fc = blurP[0...3].reduce(0, +) / 4 / max(blurP[kr], 1e-30)
            print(String(format: "ring: diameter %.1f µas (where the image, averaged round the hole, peaks); central dip at 20 µas f_c = %.2f (EHT M87*: 42 ± 3 µas, f_c < 0.1; Sgr A*: 51.8 ± 2.3 µas)", 2 * (Double(kr) + 0.5) * 0.5, fc))
            let prof = blurP, k = prof.indices.max { prof[$0] < prof[$1] }!
            var rp = (Double(k) + 0.5) * 0.5   // (refined by a parabola through the peak and its neighbours)
            if k > 0 && k < nb - 1 { let a = prof[k - 1], b = prof[k], c = prof[k + 1], d = a - 2 * b + c; if d < 0 { rp += 0.25 * (a - c) / d } }
            if ProcessInfo.processInfo.environment["BH_RINGPROF"] != nil { print(String(format: "(peak of the 20 µas image's profile: %.1f µas across)", 2 * rp)) }
            if ProcessInfo.processInfo.environment["BH_RINGPROF"] != nil {
                var raw = [Double](repeating: 0, count: nb)
                for y in 0..<hh { for x in 0..<w { let dx = Double(x) + 0.5 - cx, dy = cy - (Double(y) + 0.5), b = Int((dx * dx + dy * dy).squareRoot() * pixUas / 0.5); if b < nb { raw[b] += I[y * w + x] } } }
                print("ring profile (r µas: blurred, raw):", stride(from: 0, to: nb, by: 8).map { String(format: "%.0f: %.2f %.2f", Double($0) * 0.5, prof[$0], cnt[$0] > 0 ? raw[$0] / cnt[$0] : 0) }.joined(separator: "  "))
            }
        }
        print(String(format: "polarisation: net |m| %.1f%%, ⟨|m|⟩ %.1f%% per pixel (%.2f µas), %.1f%% at 20 µas (EHT 2017 M87*: net 1–3.7%%, ⟨|m|⟩ 5.7–10.7%%)", 100 * n0, 100 * m0, pixUas, 100 * m1))
    }
    print(String(format: "r = %.2f M   gas %.1f ms   trace %.1f ms   shade %.1f ms", cam.dist, bakeMs < 1e9 ? bakeMs : 0, traceMs, shadeMs))
    coronaPrefill(cfg.supply, cfg.mass, cfg.spin, cfg.charge, cfg.torque)   // (a still prints once: solved now, not in the background)
    if let t = tides(cam, renderer.disc) { print(t) }   // (gas: with --bench)
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let big = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: srgb, bitmapInfo: info)!
    tex.getBytes(big.data!, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
    let out = CGContext(data: nil, width: sz[0], height: sz[1], bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info)!
    out.interpolationQuality = .high
    out.draw(big.makeImage()!, in: CGRect(x: 0, y: 0, width: sz[0], height: sz[1]))
    do { try NSBitmapImageRep(cgImage: out.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)) }
    catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    exit(0)
}
if let path = opt("--render") { renderStill(path) }

// ── the app ──
final class SpaceView: MTKView {
    var keys = Set<UInt16>(), drag = D2(), tapped = Set<UInt16>(), shift = false
    var onKey: (UInt16) -> Void = { _ in }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        guard !e.isARepeat, !e.modifierFlags.contains(.command) else { return }
        keys.insert(e.keyCode); tapped.insert(e.keyCode); onKey(e.keyCode)
    }
    override func keyUp(with e: NSEvent) { keys.remove(e.keyCode) }
    override func flagsChanged(with e: NSEvent) { shift = e.modifierFlags.contains(.shift) }
    override func mouseDragged(with e: NSEvent) { drag += D2(e.deltaX, e.deltaY) * 0.003 }
    func input() -> Input {
        // (a tap shorter than a frame still counts)
        func k(_ c: UInt16) -> Double { keys.contains(c) || tapped.contains(c) ? 1 : 0 }
        defer { tapped = []; drag = D2() }
        return Input(fwd: k(13) - k(1), side: k(2) - k(0), yaw: k(123) - k(124), pitch: k(126) - k(125), drag: drag,
                     boost: shift, fall: k(3) > 0, reset: k(15) > 0, sling: k(5) > 0)
    }
    override func resignFirstResponder() -> Bool { releaseAll(); return true }   // (typing a name mustn't leave a key held down)
    func releaseAll() { keys = []; tapped = []; shift = false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let viewport = Viewport(renderer)
    var window: NSWindow!, view: SpaceView!, panel: PanelHost!
    let hud = NSTextField(labelWithString: "")
    var showHelp = true

    func applicationDidFinishLaunching(_ n: Notification) {
        FlowGrid.budgetMs = 4   // (GPU ms a frame for the gas)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Black Hole"; window.center(); window.delegate = self; window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary; window.minSize = NSSize(width: 480, height: 300)
        view = SpaceView(frame: window.contentLayoutRect, device: renderer.dev)
        view.colorPixelFormat = .bgra8Unorm; view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.preferredFramesPerSecond = prefs.fps; view.delegate = viewport
        hud.font = .monospacedSystemFont(ofSize: 12, weight: .regular); hud.textColor = NSColor(white: 1, alpha: 0.75)
        hud.maximumNumberOfLines = 0; hud.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hud)
        NSLayoutConstraint.activate([hud.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), hud.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14)])
        let box = NSView(frame: view.frame); view.autoresizingMask = [.width, .height]
        panel = PanelHost(Control(viewport))
        box.addSubview(view); box.addSubview(panel); window.contentView = box
        // BH_STATS=1: print the frame statistics once a second (to measure the app itself); BH_TURN=1 also keeps the camera turning,
        // so that every frame traces its rays again, as in flight
        let env = ProcessInfo.processInfo.environment, logStats = env["BH_STATS"] != nil, turning = env["BH_TURN"] != nil
        var logged = Date()
        viewport.input = { [unowned self] in var i = view.input(); if turning { i.yaw += 0.5 }; return i }
        viewport.onFrame = { [unowned self] in
            updateHUD($0, $1, $2)
            if logStats && Date().timeIntervalSince(logged) >= 1 { logged = Date(); print($2); fflush(stdout) }
            let was = panel.control.open; panel.follow()
            if was && !panel.control.open { window.makeFirstResponder(view) }
        }
        view.onKey = { [unowned self] in
            if $0 == 4 { showHelp.toggle() }          // H
            if $0 == 49 { viewport.paused.toggle() }  // space
            if $0 == 14 { var l = panel.control.look; l.ringEddies.toggle(); panel.control.look = l }   // E
        }
        window.makeKeyAndOrderFront(nil); window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
    }
    func span(_ t: Double) -> String {
        let units: [(Double, String)] = [(31557600, "year"), (86400, "day"), (3600, "hour"), (60, "min"), (1, "s")]
        let i = units.firstIndex { t >= $0.0 } ?? 4, u = units[i]
        func name(_ n: Double, _ k: Int) -> String { String(format: "%.0f ", n) + units[k].1 + (k < 3 && n != 1 ? "s" : "") }
        if i == 4 { return String(format: t < 10 ? "%.1f s" : "%.0f s", t) }
        let low = units[i + 1], whole = floor(t / u.0), rest = floor((t - whole * u.0) / low.0)
        return rest > 0 && whole < 1000 ? name(whole, i) + " " + name(rest, i + 1) : name(whole, i)
    }
    func updateHUD(_ c: Cam, _ f: Flight, _ stats: String) {
        var s = ""
        if f.mode != .free || showHelp {
            s = String(format: "r = %.2f M", c.dist)
            if length(f.beta) > 0 { s += String(format: "   speed %.0f%%", 100 * length(f.beta)) }
            if f.mode != .free { s += c.dist < renderer.disc.RH ? "   inside the event horizon" : f.sling ? "   slingshot" : "   falling" }
            if c.slow > 0 { s += "   1 hour here = \(span(3600 * c.slow)) on Earth" }
            if f.mode != .free && c.slow > 0 { let m = 4.925e-6 * cfg.mass; s += "\nOn board: \(span(f.ship * m))   On Earth: \(span(f.home * m))" }   // (an M is that many seconds)
            if f.mode == .stopped { s += " — end of the fall (R to return)" }
        }
        if showHelp, let t = tides(c, renderer.disc) { s += "\n" + t }
        if (showHelp || cfg.ringEddies) && renderer.eddyTime >= 0 && cfg.flow > 0 {   // the census (Diagnostics.swift): Okubo–Weiss anticyclonic cores
            let n = renderer.eddies, ringed = cfg.ringEddies ? min(n, Renderer.maxMarks) : 0
            s += (s.isEmpty ? "" : "\n") + "Eddies: \(n)" + (ringed > 0 ? (ringed < n ? "   (largest \(ringed) ringed)" : "   (ringed)") : "")
            s += cfg.stir > 0 || cfg.magnet > 0 ? "   — made by the stirring" + (cfg.magnet > 0 ? " and field loops" : "") : "   — formed by the flow itself"
        }
        // the radio view: its total flux at 230 GHz, as the EHT measures it, S = (2kν²/c²) Σ T_b ΔΩ, for a real hole (its distance)
        if showHelp && cfg.hot, let src = Sources.all.first(where: { $0.disk == 3 && $0.mass.v == cfg.mass }), renderer.meanTb > 0 {
            let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12, w = cfg.fov * Double.pi / 180 * c.dist * tg
            let k: Double = 2 * 1.380_649e-16 * cfg.nu * cfg.nu / (2.997_924_58e10 * 2.997_924_58e10), sr: Double = w * w * renderer.radioAspect
            let jy = k * renderer.meanTb * 1e9 * sr / 1e-23
            s += (s.isEmpty ? "" : "\n") + String(format: "%@ at %.0f GHz: %.2f Jy in view", src.name, cfg.nu / 1e9, jy)
        }
        if showHelp { s += "   \(stats)\nWASD move   arrows / drag look   Shift faster   F fall in   G slingshot   R reset   Space freeze disc   E ring eddies   H hide this\nSettings and wallpapers: top right corner" }
        if hud.stringValue != s { hud.stringValue = s }
    }
    @objc func settings() { panel.control.pinned.toggle() }
    func applicationWillTerminate(_ n: Notification) { panel.control.flush() }
    func windowDidResignKey(_ n: Notification) { view.releaseAll() }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
}

// ── the wallpaper: the same view in a window behind the desktop icons ──
final class WallpaperApp: NSObject, NSApplicationDelegate {
    let viewport = Viewport(renderer, wallpaper: true)
    var window: NSWindow!, view: MTKView!, item: NSStatusItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        // (made at full size: what is drawn in a window that started out empty never reaches the screen)
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true; window.isReleasedWhenClosed = false; window.backgroundColor = .black
        view = MTKView(frame: NSRect(origin: .zero, size: frame.size), device: renderer.dev)
        view.colorPixelFormat = .bgra8Unorm; view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.preferredFramesPerSecond = prefs.fps; view.delegate = viewport
        window.contentView = view
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 2   // (at a dozen frames a second, two are plenty)
        fit(); window.orderFront(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(fit), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(shown), name: NSWindow.didChangeOcclusionStateNotification, object: window)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "circle.circle.fill", accessibilityDescription: "Black Hole Wallpaper")
        item.menu = NSMenu()
        reload()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload), name: Saved.changed, object: nil, suspensionBehavior: .deliverImmediately)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in rest() }
        NSApp.deactivate()   // leave the keyboard with whatever was in use
        malloc_zone_pressure_relief(nil, 0)   // give back what working out the turbulence took: freed, but otherwise kept on hand
    }
    @objc func shown() { if window.occlusionState.contains(.visible) { viewport.refresh(); go() } }
    /// Paused by hand: the picture stays as it is, and the memory behind it is given back until it carries on
    private var stopped = false
    @objc func pause() {
        stopped.toggle()
        if stopped { view.isPaused = true; viewport.release(); malloc_zone_pressure_relief(nil, 0) } else { viewport.refresh(); go() }
        reload()
    }
    private func go() { if !stopped { view.isPaused = false } }
    @objc func pick(_ m: NSMenuItem) {
        var s = Saved.load(); s.current = m.representedObject as? UUID; s.save(); reload()
    }
    /// takes over whatever the settings file says now
    @objc func reload() {
        let s = Saved.load(), w = s.wallpaper, menu = item.menu!
        menu.removeAllItems()
        for v in s.wallpapers {
            let m = menu.addItem(withTitle: v.name, action: #selector(pick(_:)), keyEquivalent: "")
            m.target = self; m.representedObject = v.id; m.state = v.id == w.id ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: stopped ? "Resume" : "Pause", action: #selector(pause), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Turn Off Black Hole Wallpaper", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        viewport.pace = s.wallSpeed; onBattery = s.onBattery
        var new = w; new.name = ""   // (a new name is no reason to draw it again)
        if prefs != s.wall { prefs = s.wall; viewport.restart(); go() }
        if new != current { current = new; viewport.show(w.look, from: w.flight); go() }
        stillSoon()
    }

    // ── the desktop picture: a still of the chosen wallpaper, so that a black hole still shows with the wallpaper paused or off ──
    // Made by this app's own still renderer (--render), in a process of its own at low priority, at the largest screen's size in
    // pixels and the still renderer's full quality; set as every screen's desktop picture, under the wallpaper's window. Kept in
    // Stills, named for what it shows, so a wallpaper picked again is set at once; the others are cleared out.
    private var stillJob: Process?, stillTimer: Timer?, stillWanted = ""
    private func stillSoon() {   // (after the settings have held still for a moment: a slider being dragged changes them many times)
        stillTimer?.invalidate()
        stillTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.makeStill() }
    }
    private func makeStill() {
        let s = Saved.load(), w = s.wallpaper
        guard let screen = NSScreen.screens.max(by: { $0.frame.width * $0.backingScaleFactor < $1.frame.width * $1.backingScaleFactor }),
              let exe = Bundle.main.executablePath else { return }
        let W = Int(screen.frame.width * screen.backingScaleFactor), H = Int(screen.frame.height * screen.backingScaleFactor)
        // what the picture depends on: the look, the view, the gas detail, the size and this build of the renderer
        var what = Data(); let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        what += (try? e.encode(w.look)) ?? Data(); what += (try? e.encode([w.at.x, w.at.y, w.at.z, w.yaw, w.pitch, Double(s.wall.gas), Double(W), Double(H)])) ?? Data()
        what += Data(((try? FileManager.default.attributesOfItem(atPath: exe)[.modificationDate] as? Date)?.description ?? "").utf8)
        var h: UInt64 = 0xcbf2_9ce4_8422_2325; for b in what { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }   // (FNV-1a: the same every run)
        let key = String(h, radix: 16), dir = Saved.folder.appendingPathComponent("Stills"), out = dir.appendingPathComponent("\(key).png")
        if key == stillWanted { return }
        stillWanted = key
        if FileManager.default.fileExists(atPath: out.path) { setDesktop(out, keep: out); return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stillJob?.terminate()
        let tmp = dir.appendingPathComponent(".\(key)-\(getpid()).png"), p = Process()
        p.executableURL = URL(fileURLWithPath: exe); p.qualityOfService = .utility
        p.arguments = ["--render", tmp.path, "--size", "\(W)x\(H)", "--ss", "1", "--wallid", w.id.uuidString]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] q in
            DispatchQueue.main.async {
                guard let self, self.stillJob === q else { try? FileManager.default.removeItem(at: tmp); return }
                self.stillJob = nil
                guard q.terminationStatus == 0, key == self.stillWanted, (try? FileManager.default.moveItem(at: tmp, to: out)) != nil else {
                    try? FileManager.default.removeItem(at: tmp); if key == self.stillWanted { self.stillWanted = "" }; return
                }
                self.setDesktop(out, keep: out)
            }
        }
        stillJob = p
        do { try p.run() } catch { stillJob = nil; stillWanted = "" }
    }
    private func setDesktop(_ url: URL, keep: URL) {
        for screen in NSScreen.screens {
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true])
        }
        // the older stills: no longer shown anywhere
        let dir = keep.deletingLastPathComponent()
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "png" && f.lastPathComponent != keep.lastPathComponent && !f.lastPathComponent.hasPrefix(".") {
            try? FileManager.default.removeItem(at: f)
        }
    }
    private var current: Wallpaper?, onBattery = false
    @objc func fit() { if let s = NSScreen.screens.first { window.setFrame(s.frame, display: true); go() }; if item != nil { stillSoon() } }
    /// Holds still on battery, and while the app itself is in use and needs the GPU.
    private var ticks = 0
    func rest() {
        // give back what has been freed since (starting up, a new view or look): kept on hand otherwise, it can be hundreds of MB.
        // (Every half minute: when there is nothing to give back, it costs next to nothing.)
        ticks += 1; if ticks % 30 == 0 { malloc_zone_pressure_relief(nil, 0) }
        let source = IOPSGetProvidingPowerSourceType(IOPSCopyPowerSourcesInfo().takeRetainedValue()).takeUnretainedValue() as String
        let busy = NSRunningApplication.runningApplications(withBundleIdentifier: "local.blackhole").contains { $0.isActive }
        if stopped { return }
        let hold = (source == kIOPMBatteryPowerKey && !onBattery || busy) && viewport.ready   // (never before there is a finished picture to hold)
        if view.isPaused != hold { view.isPaused = hold }
    }
}

let app = NSApplication.shared
if isWallpaper {
    let wallpaper = WallpaperApp()
    app.setActivationPolicy(.accessory); app.delegate = wallpaper
    withExtendedLifetime(wallpaper) { app.run() }
    exit(0)
}
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
let bar = NSMenu(), appItem = NSMenuItem(), viewItem = NSMenuItem(), appMenu = NSMenu(), viewMenu = NSMenu(title: "View")
let se = appMenu.addItem(withTitle: "Settings", action: #selector(AppDelegate.settings), keyEquivalent: ","); se.target = delegate
appMenu.addItem(withTitle: "Quit Black Hole", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
let fs = viewMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
fs.keyEquivalentModifierMask = [.command, .control]
appItem.submenu = appMenu; viewItem.submenu = viewMenu; bar.addItem(appItem); bar.addItem(viewItem)
app.mainMenu = bar
app.run()
