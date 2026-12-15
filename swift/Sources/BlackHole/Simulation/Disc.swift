// The disc's structure on the CPU: its temperature at each radius and the colours that go with it, as tables for the shader.
import Foundation
import simd
import KerrPhysics

// ─────────────────────────── the disc ───────────────────────────
// The disc's temperature is the Rust simulator's (KerrPhysics): Page–Thorne flux with a torque at the inner edge (Agol & Krolik 2000),
// plus the light the hole bends back onto the disc (Returning), and inside the innermost stable orbit the plunging gas, which carries
// the edge's temperature in and cools as it expands. The atmosphere's colour correction (Done et al. 2012) makes the spectrum harder
// than the effective temperature: f T_eff, diluted by f⁻⁴. All of it for a charged hole too.
struct Disc {
    static let N = 256            // entries in the radial and the colour tables
    static let BLO = log(300.0), BHI = log(1.0e6)   // colour table's range in ln T
    let RH = Kerr.horizon(a: settings.spin, q: settings.charge)
    var RIN = 0.0, EI = 0.0, LI = 0.0, ETA = 0.0, FPEAK = 0.0, TPEAK = 0.0

    /// what the gas supply makes of the flow (nil: the brightness was set by hand); the thin disc starts at RTR, a hot, faint flow inside it
    var state: Accretion.State?
    var RTR = 0.0, MDOT = 0.0

    /// the returning light's flux, in the units of Kerr.diskFlux (nil: none)
    var back: ((Double) -> Double)?
    private var refY = 1.0

    /// The light the hole bends back onto the disc (KerrPhysics Returning: traced on the CPU, a fifth of a second), kept for the
    /// spacetime and disc it was traced for
    private static var returned: (key: [Double], value: Returning)?
    private static let lock = NSLock()

    static func returning() -> Returning? {
        guard settings.returning else { return nil }

        let key = [settings.spin, settings.charge, settings.edge, settings.torque]

        lock.lock()
        defer { lock.unlock() }
        if let r = returned, r.key == key { return r.value }

        let r = Returning.compute(a: settings.spin, q: settings.charge, rOut: settings.edge, torque: settings.torque)

        returned = (key, r)
        return r
    }

    var returned: Returning?

    init() {
        let a = settings.spin, q = settings.charge, j = settings.torque
        returned = Disc.returning()

        if let r = returned {
            let rin = Kerr.isco(a: a, q: q)
            back = { $0 >= rin ? r.at($0) : 0 }
        }

        RIN = Kerr.isco(a: a, q: q)

        if settings.supply > 0 { state = Accretion.state(supply: settings.supply, mSun: settings.mass, a: a, q: q, j: j, rOut: settings.edge) }
        else if settings.fed.count == 3, settings.fed[0] > 0, settings.fed[1] == settings.mass, settings.fed[2] == settings.light {
            // a hot-flow preset (M87*, Sgr A*): its measured feeding, far below ṁ_crit, leaves no thin disc near the hole (Narayan & Yi
            // 1995), so the visible-light view shows none, not a cold disc reaching the ISCO; the radio view keeps its fitted density
            state = Accretion.state(supply: settings.fed[0] * Accretion.eddingtonRate(mSun: settings.mass), mSun: settings.mass, a: a, q: q, j: j, rOut: settings.edge)
        }

        RTR = state.map { min($0.truncation, 1e6) } ?? RIN
        MDOT = state?.mdot ?? 0

        let el = Kerr.circularEL(RIN, a: a, q: q)

        EI = el.e
        LI = el.l
        ETA = Kerr.efficiency(a: a, q: q, j: j)

        var peak = 0.0, r = RIN

        while r < max(settings.edge, 40 * RIN) {
            peak = max(peak, Kerr.diskFlux(r, a: a, q: q, j: j))
            r *= 1.002
        }

        FPEAK = peak

        // the peak of the disc's own light sets the scale: what returns heats it beyond that
        TPEAK = Kerr.diskPeakTemperature(a: a, q: q, mSun: settings.mass, mdotEdd: settings.light, j: j)
        TPEAK = clamp(TPEAK, 500, 2e5)   // (what the colour table covers, with room for colour correction and Doppler shifts)
        refY = Disc.blackbody(TPEAK).y
    }

    private func radius(_ i: Int) -> Double {
        let u = Double(i) / Double(Disc.N - 1)
        return RH + (settings.edge - RH) * u * u
    }
    private func flux(_ r: Double) -> Double { Kerr.diskFlux(r, a: settings.spin, q: settings.charge, j: settings.torque) + (back?(r) ?? 0) }

    /// effective temperature, K, from the horizon out
    func teff(_ r: Double) -> Double {
        if r < RTR * 0.999 && RTR > RIN * 1.0001 { return 0 }   // a hot flow: what little it radiates, it radiates in the radio and X-rays
        if r >= RIN { return TPEAK * pow(max(flux(r), 0) / FPEAK, 0.25) }

        let edge = TPEAK * pow(max(flux(RIN * 1.0001), 0) / FPEAK, 0.25)
        return edge * Kerr.plungeTemperature(r, a: settings.spin, q: settings.charge)
    }

    /// colour temperature over effective, f
    func fcol(_ T: Double) -> Double { settings.fcol > 0 ? settings.fcol : Spectrum.colourCorrection(T) }

    /// returning light's share of the peak (1 when there is none): how much hotter it makes the hottest ring
    var boost: Double { back == nil ? 1 : pow((0..<400).map { flux(RIN * pow(40, Double($0) / 399)) }.max()! / FPEAK, 0.25) }

    // tables for the GPU: (colour temperature, dilution f⁻⁴) against radius, and ln XYZ against ln T
    var radialTable: [Float] {
        (0..<Disc.N).flatMap { i -> [Float] in
            let T = teff(radius(i)), f = fcol(T)
            return [Float(f * T), Float(pow(f, -4))]
        }
    }

    /// CIE 1931 XYZ of a blackbody (Planck's law × colour matching functions at 10 wavelengths)
    static let lam = [0.395, 0.427, 0.459, 0.491, 0.523, 0.555, 0.587, 0.619, 0.651, 0.683]   // µm
    static let cmfW: [D3] = [D3(0.00015, 0.00003, 0.00112), D3(0.00746, 0.00027, 0.03741), D3(0.00925, 0.00170, 0.05410),
                             D3(0.00086, 0.00709, 0.01412), D3(0.00299, 0.02445, 0.00225), D3(0.01655, 0.03194, 0.00018),
                             D3(0.03191, 0.02555, 0.00001), D3(0.02789, 0.01235, 0.0), D3(0.00864, 0.00335, 0.0), D3(0.00092, 0.00049, 0.0)]

    static func blackbody(_ T: Double) -> D3 {
        var s = D3()

        for i in 0..<10 {
            let l: Double = lam[i], l5: Double = l * l * l * l * l, e: Double = exp(min(14387.77 / (l * T), 80)) - 1
            s += cmfW[i] / (l5 * e)
        }

        return s
    }

    /// The same units for light with I_λ = 1/λ (cgs, λ in cm), as a jet's is (KerrPhysics Jet): blackbody() is B_λ / 2hc² with λ in µm,
    /// 2hc² = 1.191×10⁻⁵ erg cm² s⁻¹, so B_λ (cgs) = 1.191×10¹⁵ blackbody(). In a band k times the visible's frequency, a ν^−1
    /// spectrum shown as the blackbodies are (I(kν)/k³) is k⁴ fainter.
    var perInverseLambda: D3 {
        var s = D3()
        for i in 0..<10 { s += Disc.cmfW[i] * (1e4 / Disc.lam[i]) }

        return s / (1.191e15 * refY * pow(settings.band, 4))
    }

    // tint: above some 5000 K everything looks blue-white. Then the hottest gas is shown as 7500 K would look, and cooler gas
    // redder to match, as telescopes' pictures do. Only the hue changes, never the brightness.
    func colourTable(tint: Double) -> [SIMD4<Float>] {
        let hot = clamp((TPEAK - 5000) / 5000, 0, 1) * tint
        return (0..<Disc.N).map {
            let T = exp(mix(Disc.BLO, Disc.BHI, Double($0) / Double(Disc.N - 1))), like = clamp(7500 * pow(T / TPEAK, 1.5), 1500, 20000)
            var c = Disc.blackbody(T / settings.band) / refY   // (seen in a band k times the visible's frequency: as T/k looks to the eye)

            if hot > 0 {
                let k = Disc.blackbody(exp(mix(log(T), log(like), hot)))
                c = k * (c.y / k.y)
            }

            return SIMD4(Float(log(max(c.x, 1e-30))), Float(log(max(c.y, 1e-30))), Float(log(max(c.z, 1e-30))), 0)
        }
    }
}

// ─────────────────────────── the camera ───────────────────────────
