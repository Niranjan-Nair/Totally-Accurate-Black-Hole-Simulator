// Everything you can change while the app runs, and where it is kept. Both apps read and write the same file.
import Foundation
import KerrPhysics

/// What the black hole, its disc and the picture are like. Every wallpaper has its own.
struct Settings: Codable, Equatable {
    // the black hole
    // The defaults look a little like Gargantua in Interstellar (James, von Tunzelmann, Franklin & Thorne 2015): a thin, smooth, warm
    // disc seen nearly edge on. Unlike the film's, it keeps the physics the film left out, so the side coming towards you is brighter.
    var spin = 0.6                // a/M (the film's pictures used 0.6, so the shadow stays round); negative: turning against the disc
    var charge = 0.0              // Q/M; spin² + charge² < 1 (real black holes are neutral: plasma shorts out any charge)
    var mass = 1e8                // M☉ (Gargantua: 100 million Suns)
    var light = 2.5e-6            // luminosity / Eddington (with the mass, this sets the disc's temperature: here a warm golden white)
    var supply = 0.0              // gas reaching the hole, M☉ per year: with it, KerrPhysics Accretion sets the brightness and the flow; 0: set by hand
    // a hot-flow preset's measured feeding (ṁ, Eddington units), with the mass and brightness it was set with: while those are
    // unchanged and the supply is off, it sets the flow's state (where the thin disc starts, if anywhere), as a supply would
    var fed = [Double]()
    var flux = 0.0                // magnetic flux that gas carries onto the hole, φ = Φ/√(Ṁ r_g² c): with spin, KerrPhysics Jet sets the jets
    // the disc
    var edge = 30.0               // outer edge, M (the most the model allows)
    var height = 0.02             // scale height / radius of the gas (as thin as the model allows)
    var profile = false           // with no supply: `height` is the most H/R, at 9/4 r_in, falling outwards as a radiation-pressure disc's does (the thin-disc presets)
    var depth = 10.0              // mean optical depth, top to bottom (opaque, as the film's disc looks)
    var contrast = 0.35           // spread of ln(density) (0 = smooth disc; this is smooth, with streaks)
    var grain = 0.7               // how much of that is in small eddies rather than big clumps
    var fray = 1.0                // the turbulence finer than the gas map: 1 = as much as MHD turbulence has (21% of ln ρ's variance), 0 = none
    var swell = 0.05              // spread of ln(thickness)
    var ragged = 0.6              // how far the outer edge wanders in and out, M
    var speed = 12.0              // simulated time, M per second
    var shadows = 0.6             // how deep the shadows are that clouds cast in the corona's light, 0–1
    // the gas dynamics (from the Rust simulator): the large scale of the disc, under the turbulence above
    var flow = 1.0                // how much of the simulated flow's over-density shows (0: none, 1: all of it)
    var stir = 1.0                // strength of the stirring that stands in for the magnetorotational instability
    var alpha = 0.1               // Shakura–Sunyaev viscosity
    var magnet = 1.0              // the gas's magnetic field, next to what 3-D simulations of the MRI settle to (β ~ 10–100); 0: none
    var resist = 0.02             // resistivity, as η/(c_s²/Ω): lets field lines reconnect
    var fieldLines = false        // draw the field lines into the gas
    var deep = false              // the 3-D gas (MHDDisc) shapes the inner disc's density (experimental)
    var ringEddies = false        // diagnostic: ring the largest eddies in the gas (and count them all). (Was `markEddies`, on by default: renamed so saved settings start with it off)
    var solver = 1.0              // the fluid's Riemann solver: 1 HLLC with the MC limiter; 0 Rusanov with minmod (the first version)
    var epicycles = false         // true: the fluid's gravity gives Kerr's epicyclic frequencies and shear exactly (flowGrav), at the cost of steps up to 2.5× shorter round a fast-spinning hole
    var fargo = true              // orbital advection (Masset 2000): steps set by the gas's motion relative to its orbit, not by the orbit
    var plunge = false            // simulate the gas inside the innermost stable orbit too (its fast fall sets a step ~2.5× shorter)
    // the disc's temperature (from the Rust simulator)
    var torque = 0.1              // stress at the inner edge (Agol & Krolik 2000), in units of the ISCO's; 0: Novikov–Thorne's zero-torque edge
    var returning = true          // heat the disc with its own light that the hole bends back onto it
    // ── the hot flow: a radio picture of a hot, thick flow, as the Event Horizon Telescope sees M87* and Sgr A* ──
    var hot = false
    var hotMass = 6.6e10     // M☉: the scale of the flow (its density and field, in physical units)
    var nu = 2.3e11          // Hz: the observing frequency (230 GHz, the EHT's)
    var ne0 = 3.0e5          // cm⁻³: electron density at r = 1 M
    var hotH = 0.5           // scale height over radius
    var beta0 = 10.0         // plasma β (gas over field pressure) at the midplane
    var rHigh = 10.0         // ion-to-electron temperature ratio where β is high (Mościbrodzka et al. 2016)
    var jet = 1.0            // the jet sheath, next to its Blandford–Znajek power
    var spot = 0.0           // an orbiting hotspot, next to its surroundings
    var spotR = 9.0          // M: its orbit
    var pol = false          // polarisation ticks
    var pitch = 45.0         // degrees: the field's spiral, from the toroidal
    var vert = 0.5           // the field's vertical share
    var hotTurb = 0.3        // clumpiness
    var tbRef = 1.0e11       // K: the brightness temperature shown as white
    var fcol = 0.0                // colour correction f = T_colour / T_eff; 0: from each ring's temperature (Done et al. 2012)
    var band = 1.0                // observing band, as its frequency over the visible's (Planck depends on ν/T only)
    // the picture
    var tint = 0.0                // colours stretched to tell temperatures apart, where they would all look blue (0 = as the eye would see it)
    var flare = 0.7               // bright light smeared sideways, as widescreen lenses do
    var grain35 = 0.25            // film grain
    var wide = false              // widescreen bars
    var exposure = 6.0
    var glare = 0.05              // fraction of the light scattered into the halo
    var sky = 0.2                 // background exposure
    var roll = 0.16               // camera roll, radians
    var fov = 77.32               // degrees across

    static let maxSpin = 0.998
    private static var sgCache: (key: [Double], r: Double)?
    static func selfGravity(_ supply: Double, _ mass: Double, _ a: Double, _ q: Double) -> Double {   // (a tenth of a second: kept)
        let key = [supply, mass, a, q]
        if let c = sgCache, c.key == key { return c.r }
        let r = Accretion.selfGravityRadius(supply: supply, mSun: mass, a: a, q: q); sgCache = (key, r); return r
    }
    /// A thin disc's thickness and opacity at accretion rate `mdot` (Ṁc²/L_Edd), from Shakura & Sunyaev's radiation-pressure
    /// region (KerrPhysics Kerr.ssThickness, ssOpticalDepth): the most H/R, and the least optical depth top to bottom, over the inner
    /// 100 M, each within what the model draws (H/R 0.005–0.3, opacity 1–40: beyond 40 the disc looks the same, solid).
    static func thinShape(mdot: Double, a: Double, q: Double, j: Double, alpha: Double) -> (height: Double, depth: Double) {
        let ri = Kerr.isco(a: a, q: q), eta = Kerr.efficiency(a: a, q: q, j: j), l = mdot * eta   // (they take L/L_Edd = η Ṁc²/L_Edd)
        var hr = 0.0, tau = Double.infinity, r = ri * 1.01
        while r < 100 {
            hr = max(hr, Kerr.ssThickness(r, a: a, q: q, mdotEdd: l, j: j))
            tau = min(tau, 2 * Kerr.ssOpticalDepth(r, a: a, q: q, mdotEdd: l, alpha: alpha, j: j))
            r *= 1.02
        }
        return (min(max(hr, 0.005), 0.3), min(max(tau, 1), 40))
    }

    /// the same, with nothing the physics can't cope with
    /// One of the real black holes, as measured: its mass, spin and tilt, and its own measured feeding (so the gas supply is turned off:
    /// left on, it would set the brightness and the hot flow's density in place of the measurements), and the camera it is seen from.
    func preset(_ src: Sources.Source) -> (Settings, Flight) {
        var l = self
        let cam = Sources.camera(src, eht: true)
        l.spin = src.spin.v; l.charge = 0; l.mass = src.mass.v; l.fov = cam.fov; l.roll = 0; l.supply = 0
        // what the source doesn't measure goes back to the defaults, not whatever was set before (after 3C 273, a 0.3-thick disc out
        // to 1000 M, the 3-D gas and full magnetic flux carried over and buried the small holes in white)
        let d = Settings(); l.height = d.height; l.profile = false; l.edge = d.edge; l.depth = d.depth; l.torque = d.torque; l.flux = src.flux; l.deep = false; l.fieldLines = false; l.ringEddies = false
        if src.disk == 3 {
            l.hot = true; l.hotMass = src.mass.v; l.ne0 = src.ne0; l.rHigh = src.rHigh; l.beta0 = src.beta0; l.jet = src.jet; l.nu = 2.3e11
            // white at the ring's measured brightness temperature, T_b = S c² / (2 k ν² Ω), from the EHT's total 230 GHz flux and a ring
            // about a third as wide as it is across: M87* 0.5 Jy, 42 µas (2019 paper IV) → 8×10⁹ K; Sgr A* 2.4 Jy, 51.8 µas (2022 paper III)
            // → 2.6×10¹⁰ K
            l.tbRef = src.name == "Sgr A*" ? 2.6e10 : 8e9
            l.fed = [src.mdot.v, src.mass.v, l.light]
        } else {
            l.fed = []
            l.hot = false; l.light = src.mdot.v; l.fcol = src.fcol
            l.exposure = 0.5   // (a small disc against black sky: the auto-exposure meters on the frame and would burn it white)
            if src.disk == 1 {
                // the spins of these holes come from fitting Novikov–Thorne discs, with no torque at the inner edge, to their X-ray
                // spectra (McClintock et al. 2006; Zhao et al. 2021): the same disc here, or the spin wouldn't give the measured light
                l.torque = 0
                // an X-ray binary's disc reaches out to near its Roche lobe, ~10¹¹ cm, 10⁴–10⁵ M (Frank, King & Raine 2002): as far as
                // the model goes
                l.edge = 1000
                let shape = Settings.thinShape(mdot: src.mdot.v / Kerr.efficiency(a: l.spin, q: 0, j: 0), a: l.spin, q: 0, j: 0, alpha: l.alpha)
                l.height = shape.height; l.depth = shape.depth; l.profile = true   // (H is about constant, so H/R falls outwards)
            }
            if src.disk == 0 { l.depth = 0; l.light = 1e-12; l.deep = false }   // (and no 3-D gas: there is none to simulate)   // nothing falling in: no gas to see (left as it was, the auto-exposure brightens a dark disc)
        }
        return (l.sane, Flight(dist: cam.r, tilt: .pi / 2 - cam.incl * .pi / 180))
    }

    /// A template: a heavy, fast-spinning hole fed generously, nothing more. The inputs only (mass, spin, gas supply, how far out the
    /// gas lies, the magnetic flux the gas carries): what it becomes (the disc's temperature, thickness and edge, its brightness and
    /// blue magnitude, the jets' power) is left to the physics, as with any supply. The flux, 120, is enough that the thin disc drags
    /// φ ≈ 26 onto the hole: jets of ~8×10⁴⁶ erg/s, 1.4× the disc's light, as in the most powerful radio-loud quasars, whose jets
    /// carry as much as their discs shine or more (Ghisellini et al. 2014, Nature 515, 376), and they show above the disc's glare.
    /// Seen from 1400 M, 20° above the disc's plane, to take in its 1000 M.
    func quasarTemplate() -> (Settings, Flight) {
        var l = self
        l.mass = 1e9; l.spin = 0.9; l.charge = 0; l.supply = 5; l.fed = []; l.flux = 120; l.edge = 1000; l.profile = false
        l.hot = false; l.depth = 40; l.fov = 60; l.roll = 0; l.ringEddies = false; l.fieldLines = false   // (no diagnostic overlays)
        return (l.sane, Flight(dist: 1400, tilt: 20 * .pi / 180))
    }

    /// Gargantua, the black hole in Interstellar (2014), with its parameters but real physics: 10⁸ Suns (Thorne, The Science of
    /// Interstellar); spinning as fast as the story's time dilation needs (a/M ≈ 1: here 0.998, Thorne's limit for a hole fed by a
    /// disc); a thin, "anemic" disc, fed little, that "has cooled to a position-independent temperature T=4500K" (James, von
    /// Tunzelmann, Franklin & Thorne 2015, Class. Quantum Grav. 32, 065001). One temperature throughout isn't physics, and the film
    /// left out the Doppler and gravitational shifts. Here it is a Novikov–Thorne disc giving off as much light as the film's, so
    /// hottest near the hole and cooler outwards, its thickness and opacity following from how fast it is fed, and its light
    /// shifted by its motion and the hole's gravity: the side coming towards the camera brighter and bluer, the other dimmer and
    /// redder. Taking the film's disc out to 18.70 M, that is 16 000 K where it is hottest. Seen from 22 M, 8.6° above the disc: its
    /// far side lensed up over the shadow.
    func gargantua() -> (Settings, Flight) {
        var l = self, d = Settings()
        l.mass = 1e8; l.spin = Settings.maxSpin; l.charge = 0; l.supply = 0; l.fed = []; l.flux = 0; l.hot = false
        l.torque = d.torque
        // as much light as the film's disc gives: 4500 K throughout, both faces, from the innermost stable orbit out to 18.70 M (the
        // only disc radii the paper gives, its Fig. 13; it gives none for the film's own)
        let rg = 1.476625e5 * l.mass, rIn = Kerr.isco(a: l.spin, q: 0), rOut = 18.70
        l.light = 2 * .pi * (rOut * rOut - rIn * rIn) * rg * rg * 5.6704e-5 * pow(4500, 4) / Accretion.eddingtonLuminosity(mSun: l.mass)
        l.fcol = d.fcol; l.returning = d.returning
        let shape = Settings.thinShape(mdot: l.light / Kerr.efficiency(a: l.spin, q: 0, j: l.torque), a: l.spin, q: 0, j: l.torque, alpha: l.alpha)
        l.height = shape.height; l.depth = shape.depth; l.profile = true; l.edge = 60
        l.contrast = d.contrast; l.grain = d.grain; l.swell = d.swell; l.fray = d.fray
        l.deep = false; l.ringEddies = false; l.fieldLines = false; l.roll = 0.1; l.fov = 80; l.exposure = d.exposure
        return (l.sane, Flight(dist: 22, tilt: 0.15))
    }

    /// 3C 273, the first quasar identified (Schmidt 1963), as measured: the hole's mass from GRAVITY's resolved broad-line region,
    /// (2.6 ± 1.1)×10⁸ Suns, whose disc is seen about 12° from its axis (GRAVITY Collaboration 2018, Nature 563, 657); its disc's
    /// light, L_bol ≈ 10⁴⁷ erg/s (Landt et al. 2011), sets the gas supply as Ṁ = L / (η c²), with η the disc's own efficiency:
    /// ~10 M☉/yr, as 10 years of reverberation mapping also give (Ṁc²/L_Edd ≈ 9.6 at 4.1×10⁸ M☉: Zhang et al. 2019). That is
    /// past its Eddington limit, so the physics makes the disc slim and caps its light. Spin is not measured: 0.9 assumed (a broad
    /// iron line hints at fast spin, Türler et al. 2006). The magnetic flux is set so that the jets carry the power measured from
    /// the radio lobes they inflate, 7×10⁴³–4×10⁴⁴ erg/s, ~1.6×10⁴⁴ (Punsly & Kharb 2016).
    func quasar3C273() -> (Settings, Flight) {
        var l = self
        l.mass = 2.6e8; l.spin = 0.9; l.charge = 0; l.fed = []; l.flux = 0; l.edge = 1000; l.profile = false; l.torque = Settings().torque
        let eta = Kerr.efficiency(a: l.spin, q: 0, j: l.torque)
        l.supply = 1e47 / (eta * 2.997_924_58e10 * 2.997_924_58e10) / 1.989e33 * 3.156e7   // g/s → Suns a year
        l.hot = false; l.fov = 60; l.roll = 0; l.ringEddies = false; l.fieldLines = false; l.deep = false; l.exposure = 0.5
        l = l.sane   // (the disc's thickness, opacity and edge, from the supply)
        l.flux = Settings.flux(forJetPower: 1.6e44, l)
        return (l.sane, Flight(dist: 3000, tilt: (90 - 12) * .pi / 180))   // (along our line of sight: the inner disc and its fall-off)
    }

    /// The magnetic flux the gas must carry for the jets to have `power` erg/s (Blandford–Znajek, KerrPhysics Jet: P ∝ φ² below
    /// the arrested limit), given how much of it reaches the hole
    static func flux(forJetPower power: Double, _ s: Settings) -> Double {
        var one = s; one.flux = 1
        let reach = one.holeFlux, p1 = Jet.power(supply: s.supply, a: s.spin, q: s.charge, flux: 1)
        guard reach > 0, p1 > 0 else { return 0 }
        return min((power / p1).squareRoot() / reach, 50)
    }

    /// The flux that reaches the hole, of what the gas carries (`flux`): a thin disc reaching the hole drags in only about H/R of it
    /// (KerrPhysics Jet.holeFlux)
    var holeFlux: Double {
        guard supply > 0 else { return Jet.holeFlux(carried: flux, thinHR: nil) }
        let st = Accretion.state(supply: supply, mSun: mass, a: spin, q: charge, j: torque, rOut: edge)
        let reaches = st.thinDisc && st.truncation <= Kerr.isco(a: spin, q: charge) * 1.0001
        return Jet.holeFlux(carried: flux, thinHR: reaches ? Accretion.thickness(st, a: spin, q: charge, cap: 1) : nil)
    }

    var sane: Settings {
        var s = self
        s.spin = min(max(spin, -Settings.maxSpin), Settings.maxSpin); s.charge = min(max(charge, 0), 0.999 * sqrt(1 - s.spin * s.spin))   // (negative spin: the hole turns against the disc)
        if supply > 0 {   // the light follows from how much gas arrives (Ṁ = light · L_Edd / η c², as Kerr.diskPeakTemperature takes it)
            let st = Accretion.state(supply: supply, mSun: mass, a: s.spin, q: s.charge, j: torque, rOut: edge)
            s.light = min(st.mdot * Kerr.efficiency(a: s.spin, q: s.charge, j: torque) / 0.1, st.hotFlow ? 10 : st.eddington)   // (past Eddington: as bright as it gets)
            s.height = Accretion.thickness(st, a: s.spin, q: s.charge, cap: 0.3)   // (slim discs, up to H/R ≈ 0.3: Abramowicz et al. 1988)
            if st.thinDisc { s.depth = Settings.thinShape(mdot: st.mdot / 0.1, a: s.spin, q: s.charge, j: torque, alpha: alpha).depth }   // (its opacity too)
            // the hot flow, if there is one, as dense as the gas falling in makes it: the renderer's profile goes as r^−1.1 (as GRMHD fits
            // do), so it is matched to the self-similar ADAF's at 10 M
            s.hotMass = mass; s.ne0 = Accretion.hotDensity(mdot: st.mdot, mSun: mass, r: 10) * pow(10, 1.1)
            // the disc ends where its own gravity takes over (Toomre Q < 1) and it breaks up into stars, if that is nearer than its edge
            if st.thinDisc { s.edge = min(edge, max(Settings.selfGravity(supply, mass, s.spin, s.charge), 12)) }
        }
        s.edge = min(max(s.edge, 12), 1000); s.height = min(max(s.height, 0.005), 0.3); s.fov   // (s.: what the supply set above, not the slider's) = min(max(fov, hot ? 0.5 : 15), 120)   // (a radio telescope's view of a hole far away is narrow)
        return s
    }
}

/// How hard to work, and how the camera handles.
struct Prefs: Codable, Equatable {
    var pixels = 3.6              // most megapixels in the still picture (it is scaled up to the window beyond that)
    var budget = 28.0             // GPU milliseconds per frame that resolution and samples are tuned to fit
    var samples = 6.0             // fewest samples along each ray
    var gas = 1                   // detail of the gas map, 0–3
    var fps = 60                  // frame rate to aim for
    var fly = 5.0                 // flying: simulated time, M per second
    var turn = 1.2                // arrow-key turn rate, radians per second
    var aberration = 1.0          // how much motion changes the view (1 = as it should be)
}

struct Wallpaper: Codable, Equatable, Identifiable {
    var id = UUID(), name: String, at: D3, yaw: Double, pitch: Double, look = Settings()
    init(_ name: String, _ f: Flight, _ look: Settings = Settings()) { self.name = name; at = f.P; yaw = f.yaw; pitch = f.pitch; self.look = look }
    var flight: Flight { var f = Flight(); f.P = at; f.yaw = yaw; f.pitch = pitch; return f }

    /// distance in M, height above the disc plane, and how far the camera looks to the left of the hole, in radians
    static var builtIn: [Wallpaper] {
        let v: [(String, Double, Double, Double)] = [
            ("Classic", 32, 0.06, 0), ("Angled", 40, 0.45, 0), ("From Above", 52, 1.2, 0), ("From Below", 30, -0.22, 0),
            ("Close-Up", 13, 0.3, 0.1), ("Off to the Left", 24, 0.3, -0.35), ("Distant", 60, 0.1, 0), ("App Default", Cfg.START, Cfg.START_TILT, 0)]
        var look = Settings(); look.grain35 = 0   // (it would flicker at a wallpaper's frame rate)
        return v.map { var f = Flight(dist: $0.1, tilt: $0.2); f.yaw += $0.3; return Wallpaper($0.0, f, look) }
    }
}

func over(_ a: Any, _ b: Any) -> Any {
    guard let a = a as? [String: Any], let b = b as? [String: Any] else { return b }
    return a.merging(b) { over($0, $1) }
}

struct Saved: Codable, Equatable {
    var look = Settings(), prefs = Prefs()
    var wallpapers = Wallpaper.builtIn, current: UUID?
    var wall = Prefs(pixels: 2, budget: 16, fps: 12), wallSpeed = 0.25   // the wallpaper leaves most of the GPU free, and its disc runs slower
    var onBattery = false         // keep the wallpaper moving on battery

    var wallpaper: Wallpaper { wallpapers.first { $0.id == current } ?? wallpapers.first ?? Wallpaper("Default", Flight()) }

    /// (BH_HOME: another folder, so that test runs can neither read nor overwrite the real settings)
    static let folder = ProcessInfo.processInfo.environment["BH_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Black Hole")
    static let file = folder.appendingPathComponent("settings.json"), changed = Notification.Name("local.blackhole.changed")

    /// What is on disk, over the defaults, so that settings added later don't invalidate an older file.
    static func load() -> Saved {
        var fresh = Saved()
        if let d = try? Data(contentsOf: file), let old = try? JSONSerialization.jsonObject(with: d), let e = try? JSONEncoder().encode(fresh), let base = try? JSONSerialization.jsonObject(with: e) {
            var all = over(base, old) as? [String: Any] ?? [:]
            if let walls = all["wallpapers"] as? [Any], let one = (base as? [String: Any])?["wallpapers"] as? [Any], let like = one.first { all["wallpapers"] = walls.map { over(like, $0) } }
            if let m = try? JSONSerialization.data(withJSONObject: all), let s = try? JSONDecoder().decode(Saved.self, from: m) { return s }
            try? FileManager.default.copyItem(at: file, to: folder.appendingPathComponent("settings (unreadable).json"))   // never lose someone's wallpapers
        }
        // the first time: keep the view that was chosen in earlier versions
        let d = Bundle.main.bundleIdentifier == "local.blackhole.wallpaper" ? UserDefaults.standard : UserDefaults(suiteName: "local.blackhole.wallpaper")
        let n = d?.integer(forKey: "view") ?? 0
        fresh.current = fresh.wallpapers[fresh.wallpapers.indices.contains(n) ? n : 0].id
        fresh.save()
        return fresh
    }
    func save() {
        try? FileManager.default.createDirectory(at: Saved.folder, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(self) else { return }
        try? d.write(to: Saved.file, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(Saved.changed, object: "\(getpid())", userInfo: nil, deliverImmediately: true)
    }
}

/// What is in effect right now. Only the main thread may touch these.
var cfg = Settings(), prefs = Prefs()

/// A file that ships with the app: in the .app's Resources, or (run from the build folder) in SwiftPM's resource bundle
func resource(_ name: String, _ ext: String) -> URL {
    Bundle.main.url(forResource: name, withExtension: ext) ?? Bundle.module.url(forResource: name, withExtension: ext) ?? URL(fileURLWithPath: "\(name).\(ext)")
}
