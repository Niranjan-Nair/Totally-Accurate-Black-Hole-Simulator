// What the readouts show: the numbers that follow from the settings and from where the viewer is.
import Foundation
import simd
import KerrPhysics

/// The disc's absolute blue magnitude (KerrPhysics DiscSpectrum), worked out once for each set of what it depends on
private var mbCache: (key: [Double], value: Double)?
func blueMagnitude(_ supply: Double, _ m: Double, _ a: Double, _ q: Double, _ j: Double) -> Double {
    let key = [supply, m, a, q, j]
    if let c = mbCache, c.key == key { return c.value }

    let v = Accretion.absoluteMagnitude(supply: supply, mSun: m, a: a, q: q, j: j)

    mbCache = (key, v)
    return v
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

    coronaWanted = nil
    coronaBusy = true
    DispatchQueue.global(qos: .utility).async {
        let v = Corona.sed(supply: k[0], mSun: k[1], a: k[2], q: k[3], j: k[4])
        DispatchQueue.main.async {
            coronaCache = (k, v)
            coronaBusy = false
            coronaSolveNext()
        }
    }
}

/// One line of a readout
struct Fact: Equatable {
    var name: String, value: String

    init(_ n: String, _ v: String) {
        name = n
        value = v
    }
}

/// 1.23×10⁸ where it is too big or small to write out
func sci(_ x: Double, _ digits: Int = 3) -> String {
    guard x.isFinite, x != 0, abs(x) >= 1e5 || abs(x) < 1e-3 else { return String(format: "%.\(digits)g", x) }

    var e = Int(floor(log10(abs(x)))), m = String(format: "%.\(digits - 1)f", x / pow(10, Double(e)))

    if abs(Double(m)!) >= 10 {
        e += 1
        m = String(format: "%.\(digits - 1)f", x / pow(10, Double(e)))
    }

    let up = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
    return m + "×10" + (e < 0 ? "⁻" : "") + String(String(abs(e)).map { up[$0.wholeNumberValue!] })
}

/// so many M, as a length
func span(m: Double) -> String {
    let km = 1.476625 * settings.mass * m, au = km / 1.495_978_707e8
    return au > 6e4 ? sci(au / 206_265) + " pc" : au >= 0.01 ? sci(au) + " AU" : sci(km) + " km"
}

/// The tidal pull on a person 2 m tall, head to foot, in g (KerrPhysics Observer)
func tide(_ c: Cam, _ disc: Disc) -> Double? {
    guard c.dist > disc.RH * 1.01 else { return nil }

    // the camera's chart is ingoing Kerr–Schild with t reversed or not: whichever makes its velocity a unit timelike vector
    let x = c.C, e = [c.eF, c.eB, c.eU]
    let sig = [-1.0, 1.0].min { abs(Kerr.dot(Kerr.metricS(x, a: settings.spin, q: settings.charge, sig: $0), c.uo, c.uo) + 1) < abs(Kerr.dot(Kerr.metricS(x, a: settings.spin, q: settings.charge, sig: $1), c.uo, c.uo) + 1) }!
    let ev = Kerr.sym3Eigenvalues(Kerr.tidalTensorS(x, u: c.uo, e: e, a: settings.spin, q: settings.charge, sig: sig))
    guard ev.x.isFinite, ev.z.isFinite else { return nil }

    let rg = 1476.625 * settings.mass
    return max(abs(ev.x), abs(ev.z)) * 2.0 * 2.997_924_58e8 * 2.997_924_58e8 / (rg * rg) / 9.81   // (per M² → per s², over 2 m, in g)
}

func holeFacts(_ disc: Disc) -> [Fact] {
    func at(_ r: Double) -> String { String(format: "%.2f M  ·  ", r) + span(m: r) }
    return [Fact("Event horizon", at(disc.RH)), Fact("Photon orbit", at(Kerr.photonOrbit(a: abs(settings.spin), q: settings.charge, prograde: true))),
            Fact("Innermost stable orbit", at(Kerr.isco(a: settings.spin, q: settings.charge))), Fact("Hawking temperature", sci(Kerr.hawkingKelvin(a: settings.spin, q: settings.charge, massSolar: settings.mass)) + " K")]
}

/// What the gas supply has made of the flow (KerrPhysics Accretion, Corona, Wind and Jet); nothing with no supply
func flowFacts(_ disc: Disc) -> [Fact] {
    guard let st = disc.state else { return [] }

    var f = [Fact("Flow", !st.thinDisc ? "Hot flow only" : st.hotFlow ? String(format: "Thin disc beyond %.0f M, hot flow inside", st.truncation) : "Thin disc to the innermost orbit"),
             Fact("Accretion rate", sci(st.mdot) + " × Eddington"), Fact("Luminosity", sci(st.luminosity) + " erg/s"), Fact("", sci(st.eddington) + " × Eddington"),
             Fact("Efficiency", String(format: "%.2g%%", 100 * st.efficiency)), Fact("Thickness H/R", String(format: "%.3f", settings.height))]

    if st.thinDisc {
        f.append(Fact("Optical depth", String(format: settings.depth >= 40 ? "over %.0f" : "%.0f", settings.depth)))
        f.append(Fact("Heating by the corona", String(format: "%.0f%%", 100 * Accretion.coronaHeating(eddington: settings.light))))

        let sg = Settings.selfGravity(settings.supply, settings.mass, settings.spin, settings.charge), mb = blueMagnitude(settings.supply, settings.mass, settings.spin, settings.charge, settings.torque)
        if sg.isFinite { f.append(Fact("Self-gravity beyond", String(format: "%.0f M", sg))) }
        if mb < 0 { f.append(Fact("Absolute magnitude", String(format: "%.1f at 4400 Å (AB)", mb))) }
    }
    if let x = coronaSED(settings.supply, settings.mass, settings.spin, settings.charge, settings.torque) { f += [Fact("X-rays, 2–10 keV", sci(x.l2to10) + " erg/s"), Fact("Photon index Γ", String(format: "%.2f", x.gamma))] }

    if let ph = Wind.photosphere(supply: settings.supply, mSun: settings.mass, rIn: Kerr.isco(a: settings.spin, q: settings.charge), hr: settings.height, luminosity: st.luminosity) {
        f += [Fact("Wind from inside", String(format: "%.0f M", Wind.spherization(supply: settings.supply, mSun: settings.mass))), Fact("Wind photosphere", String(format: "%.0f M, %.0f K (not drawn)", ph.r, ph.T))]
    }

    if settings.flux > 0.5 {
        let hf = settings.holeFlux, fed = settings.supply > 0 ? settings.supply : (settings.fed.first ?? 0) * Accretion.eddingtonRate(mSun: settings.mass), pj = Jet.power(supply: fed, a: settings.spin, q: settings.charge, flux: hf)

        f.append(Fact("Flux on the hole", String(format: "φ = %.1f", hf) + (hf >= Jet.madFlux ? " (the most it can hold)" : String(format: " of %.0f", settings.flux))))
        f.append(Fact("Jet power", pj > 0 ? sci(pj) + " erg/s" : settings.spin == 0 ? "None: no spin" : "None"))
        if pj > 0 { f.append(Fact("", String(format: "%.0f%% of Ṁc²", 100 * Jet.efficiency(a: settings.spin, q: settings.charge, flux: hf)))) }
    }

    return f
}

/// The real hole the radio view is set to, if it is one, and how big 1 M looks from here, µas
func radioSource() -> (source: Sources.Source, uas: Double)? {
    guard settings.hot, let src = Sources.all.first(where: { $0.disk == 3 && $0.mass.v == settings.mass }) else { return nil }
    return (src, Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v))
}

func radioFacts(_ c: Cam, _ r: Renderer) -> [Fact] {
    fluxFacts(c, r) + ringFacts(r) + gasFacts(r)
}

/// The ring in the picture as the telescope's beam leaves it, measured as the EHT does (KerrPhysics Crescent)
private func ringFacts(_ r: Renderer) -> [Fact] {
    guard settings.hot, settings.beam > 0, let f = r.ring else { return [] }

    let real = radioSource(), unit = real?.uas ?? 1
    func across(_ m: Double) -> String { String(format: real == nil ? "%.1f M" : "%.1f µas", m * unit) }

    var out = [Fact("Ring diameter", across(f.diameter))]
    if let seen = real?.source.ring { out.append(Fact("", String(format: "EHT: %.1f ± %.1f µas", seen.diameter, seen.error))) }

    return out + [Fact("Ring width", across(f.width * f.diameter)), Fact("Middle", String(format: "%.0f%% as bright as the ring", 100 * f.floor)), Fact("Asymmetry", String(format: "%.2f", f.asymmetry)), Fact("Brightest side", String(format: "%.0f° left of up", f.angle))]
}

/// How the simulated gas is doing (RadioGas)
private func gasFacts(_ r: Renderer) -> [Fact] {
    guard r.simulatesRadio else { return [] }
    guard let g = r.radio else { return [Fact("Gas", r.awaitsRadio ? "Loading" : "None: shown by formulas")] }

    let left = g.settled - g.shownAt
    return [Fact("Gas simulated", String(format: "%.1f M a second", g.rate))] + (left > 0 ? [Fact("", String(format: "settling: %.0f M to go", left))] : [])
}

/// The radio view's total flux, as the EHT measures it, S = (2kν²/c²) Σ T_b ΔΩ, for a real hole (its distance is known)
private func fluxFacts(_ c: Cam, _ r: Renderer) -> [Fact] {
    guard let (src, _) = radioSource(), r.meanTb > 0 else { return [] }

    let tg = Sources.thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v) * 4.848_136_8e-12, w = settings.fov * Double.pi / 180 * c.dist * tg
    let k: Double = 2 * 1.380_649e-16 * settings.nu * settings.nu / (2.997_924_58e10 * 2.997_924_58e10), sr: Double = w * w * r.radioAspect

    return [Fact("Flux from \(src.name)", String(format: "%.2f Jy", k * r.meanTb * 1e9 * sr / 1e-23))]
}

/// A time, in its two largest units
private func time(_ t: Double) -> String {
    let units: [(Double, String)] = [(31557600, "year"), (86400, "day"), (3600, "hour"), (60, "min"), (1, "s")]
    let i = units.firstIndex { t >= $0.0 } ?? 4, u = units[i]
    func name(_ n: Double, _ k: Int) -> String { String(format: "%.0f ", n) + units[k].1 + (k < 3 && n != 1 ? "s" : "") }
    if i == 4 { return String(format: t < 10 ? "%.1f s" : "%.0f s", t) }

    let low = units[i + 1], whole = floor(t / u.0), rest = floor((t - whole * u.0) / low.0)
    return rest > 0 && whole < 1000 ? name(whole, i) + " " + name(rest, i + 1) : name(whole, i)
}

/// The readout over the picture: where the viewer is and what they would feel there
func viewerFacts(_ c: Cam, _ f: Flight, _ viewport: Viewport) -> [Fact] {
    let renderer = viewport.renderer
    let inside = c.dist < renderer.disc.RH
    var s = [Fact("Distance", String(format: "%.2f M  ·  ", c.dist) + span(m: c.dist))]

    if f.mode == .free { s.append(Fact("Speed", length(f.beta) > 0 ? String(format: "%.0f%% of light", 100 * length(f.beta)) : "At rest")) }
    else { s.append(Fact("Motion", f.mode == .stopped ? "End of fall: press R to return" : inside ? "Inside the event horizon" : f.sling ? "Slingshot" : "Free fall")) }
    if c.slow > 0 { s.append(Fact("1 hour here", time(3600 * c.slow) + " far away")) }
    if let g = tide(c, renderer.disc) { s.append(Fact("Tides", sci(g) + " g, head to foot")) }

    if f.mode != .free {   // (an M is that many seconds)
        let m = 4.925e-6 * settings.mass
        s += [Fact("Time on board", time(f.ship * m))] + (c.slow > 0 ? [Fact("Time far away", time(f.home * m))] : [])
    }

    if let a = renderer.apples.last {   // (where it is now, in the chart's time; it is seen where it was when its light left)
        let r = a.radius(at: renderer.appleTime), RH = renderer.disc.RH, torn = a.strain.map { renderer.appleTime >= $0.broke } ?? false
        s.append(Fact("Apple", r.map { $0 > RH ? String(format: "%.1f M", $0) + (torn ? "  ·  torn apart" : "") : "Inside the event horizon" } ?? (a.crossed == nil ? "Gone" : "Inside the event horizon")))
    }
    if viewport.paused { s.append(Fact("Disc", "Paused")) }

    let x = viewport.rates   // (the rate smoothed over ~20 frames; the size the rays are traced at, which follows the time budget)
    s.append(Fact("Frame rate", String(format: "%.0f fps  ·  %d × %d px", x.fps, x.w, x.h)))
    return s
}
